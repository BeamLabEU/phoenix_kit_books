defmodule PhoenixKitBooks.Drafts do
  @moduledoc "Author-scoped draft storage. A reviewed draft becomes a revision atomically."
  import Ecto.Query
  alias PhoenixKitBooks.{Books, Chapters}
  alias PhoenixKitBooks.Schemas.{Chapter, Draft}

  defp repo, do: PhoenixKit.RepoHelper.repo()

  def open(scope, book, chapter) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, current} <- Chapters.fetch_chapter(book, chapter.uuid),
         :ok <- Chapter.writable(current) do
      {:ok, working_copy(scope, current)}
    end
  end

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

  def commit(scope, book, chapter, expected, reviewed_revision, note) when is_binary(note) do
    transaction(scope, book, chapter, expected, fn draft, current ->
      if is_nil(draft.uuid), do: repo().rollback(:draft_changed)
      if String.contains?(note, <<0>>), do: repo().rollback(:not_text)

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
