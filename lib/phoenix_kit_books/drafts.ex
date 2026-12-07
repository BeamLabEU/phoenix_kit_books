defmodule PhoenixKitBooks.Drafts do
  @moduledoc """
  Author-scoped draft storage: one private working copy per author and chapter.

  A draft holds editor Markdown (no block markers) and the revision it was
  started from. Every write re-checks the caller's role and compares the
  draft's `version` with the one the page holds, so a second tab cannot
  overwrite the first unnoticed (`{:error, :draft_changed}`). A reviewed
  draft becomes a revision, and is deleted, in one transaction.
  """
  import Ecto.Query
  alias PhoenixKitBooks.{Books, Chapters}
  alias PhoenixKitBooks.Schemas.{Book, Chapter, Draft}

  defp repo, do: PhoenixKit.RepoHelper.repo()

  @doc """
  The caller's working copy of a chapter: the stored draft, or an unsaved one
  (`uuid: nil`) holding the committed text.
  """
  @spec open(Books.scope(), Book.t(), Chapter.t()) :: {:ok, Draft.t()} | {:error, atom()}
  def open(scope, book, chapter) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, current} <- Chapters.fetch_chapter(book, chapter.uuid),
         :ok <- Chapter.writable(current) do
      {:ok, working_copy(scope, current)}
    end
  end

  @doc """
  Writes `content` to the caller's draft. `expected` is the draft the page
  holds; a draft that moved on since is `{:error, :draft_changed}`.
  """
  @spec save(Books.scope(), Book.t(), Chapter.t(), Draft.t(), term()) ::
          {:ok, Draft.t()} | {:error, atom()}
  def save(scope, book, chapter, expected, content) do
    with :ok <- Chapters.validate_text(content) do
      transaction(scope, book, chapter, expected, fn draft, _ -> write_draft(draft, content) end)
    end
  end

  defp write_draft(%{content: content} = draft, content), do: draft

  defp write_draft(draft, content) do
    draft
    |> Ecto.Changeset.change(content: content, version: draft.version + 1)
    |> repo().insert_or_update!()
  end

  @doc """
  Turns the stored draft into a revision of the chapter and deletes the
  draft. `reviewed_revision` is the revision the author compared against; a
  chapter that moved on since is `{:error, :stale}`.
  """
  @spec commit(Books.scope(), Book.t(), Chapter.t(), Draft.t(), non_neg_integer(), String.t()) ::
          {:ok, Chapter.t()} | {:error, atom()}
  def commit(scope, book, chapter, expected, reviewed_revision, note) when is_binary(note) do
    transaction(scope, book, chapter, expected, fn draft, current ->
      if is_nil(draft.uuid), do: repo().rollback(:draft_changed)
      if not String.valid?(note) or String.contains?(note, <<0>>), do: repo().rollback(:not_text)

      case Chapters.save_chapter(scope, book, current, draft.content,
             base_revision: reviewed_revision,
             note: note
           ) do
        {:ok, saved} ->
          repo().delete!(draft)
          saved

        {:error, reason} ->
          repo().rollback(reason)
      end
    end)
  end

  defp working_copy(scope, chapter) do
    owner = Books.user_uuid(scope)

    repo().get_by(Draft, chapter_uuid: chapter.uuid, user_uuid: owner) ||
      %Draft{
        chapter_uuid: chapter.uuid,
        user_uuid: owner,
        content: Chapters.markdown(chapter),
        base_revision: chapter.revision
      }
  end

  defp transaction(scope, book, chapter, expected, operation) do
    repo().transaction(fn -> locked(scope, book, chapter, expected, operation) end)
  end

  defp locked(scope, book, chapter, expected, operation) do
    with {:ok, live_book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, live_book, :write),
         %Chapter{} = current <-
           repo().one(
             from(c in Chapter,
               where:
                 c.uuid == ^chapter.uuid and c.book_uuid == ^book.uuid and is_nil(c.trashed_at),
               lock: "FOR UPDATE"
             )
           ),
         :ok <- Chapter.writable(current) do
      draft = working_copy(scope, current)

      if {draft.uuid, draft.version} != {expected.uuid, expected.version},
        do: repo().rollback(:draft_changed)

      # A first edit in an already-open tab still belongs to its original base.
      draft =
        if draft.uuid,
          do: draft,
          else: %{draft | content: expected.content, base_revision: expected.base_revision}

      operation.(draft, current)
    else
      nil -> repo().rollback(:not_found)
      {:error, reason} -> repo().rollback(reason)
    end
  end
end
