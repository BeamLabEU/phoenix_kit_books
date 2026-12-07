defmodule PhoenixKitBooks.Chapters do
  @moduledoc """
  A book's chapters, their text and their history.

  Functions take the `%Book{}` the caller got from
  `PhoenixKitBooks.Books.fetch_book/3`, which is what proves they may read
  it. Every function that changes something also takes the scope and checks
  the caller's role against the database again.

  ## Saving

  `save_chapter/5` is the only way text gets in. It takes the Markdown the
  editor holds (no block markers), carries the block IDs over from the stored
  text with `PhoenixKitBooks.Blocks.attach/3`, and writes the chapter and a
  revision row in one transaction. If the result equals the stored text
  nothing is written. If the chapter has moved on since the editor loaded it,
  nothing is written and the answer is `{:error, :stale}`.
  """

  import Ecto.Query

  alias PhoenixKitBooks.{Blocks, Books, Diff, Figures}
  alias PhoenixKitBooks.Schemas.{Book, Chapter, ChapterRevision}

  # A long novel chapter is about 100 KB; this only stops a runaway paste.
  @max_bytes 2_000_000
  @max_note_length 300

  @list_fields [
    :uuid,
    :book_uuid,
    :title,
    :position,
    :kind,
    :include_in_contents,
    :heading_depth,
    :revision,
    :word_count,
    :character_count,
    :updated_by_uuid,
    :trashed_at,
    :inserted_at,
    :updated_at
  ]

  @revision_list_fields [
    :uuid,
    :chapter_uuid,
    :number,
    :word_count,
    :note,
    :author_uuid,
    :inserted_at
  ]

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # ── Reading ────────────────────────────────────────────────────────

  @doc """
  The book's chapters in reading order, **without their text** (`content` is
  `nil`): a list page does not need it. Use `fetch_chapter/2` for the text.

  With `trashed: true`, the book's trashed chapters instead.
  """
  @spec list_chapters(Book.t(), keyword()) :: [Chapter.t()]
  def list_chapters(%Book{uuid: book_uuid}, opts \\ []) do
    query =
      from(c in Chapter,
        where: c.book_uuid == ^book_uuid,
        order_by: [asc: c.position, asc: c.inserted_at, asc: c.uuid],
        select: struct(c, ^@list_fields)
      )

    query =
      if Keyword.get(opts, :trashed, false),
        do: where(query, [c], not is_nil(c.trashed_at)),
        else: where(query, [c], is_nil(c.trashed_at))

    repo().all(query)
  end

  @doc """
  The book's live outline items in reading order, **with their text**: what
  typesetting the whole book reads. A page that lists the outline uses
  `list_chapters/2`.
  """
  @spec read_outline(Book.t()) :: [Chapter.t()]
  def read_outline(%Book{uuid: book_uuid}) do
    repo().all(
      from(c in Chapter,
        where: c.book_uuid == ^book_uuid and is_nil(c.trashed_at),
        order_by: [asc: c.position, asc: c.inserted_at, asc: c.uuid]
      )
    )
  end

  @doc """
  One chapter of the book, with its text.

  `{:error, :not_found}` for a malformed UUID, a chapter of another book and
  a trashed chapter (unless `include_trashed: true`).
  """
  @spec fetch_chapter(Book.t(), term(), keyword()) :: {:ok, Chapter.t()} | {:error, :not_found}
  def fetch_chapter(%Book{uuid: book_uuid}, uuid, opts \\ []) do
    with {:ok, uuid} <- Books.cast_uuid(uuid),
         %Chapter{book_uuid: ^book_uuid} = chapter <- repo().get(Chapter, uuid),
         true <- is_nil(chapter.trashed_at) or Keyword.get(opts, :include_trashed, false) do
      {:ok, chapter}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Committed top-level headings for the selected outline entries, down to
  `depth`: a map from chapter UUID to `{level, text}` pairs in document order.
  A depth of 0 asks for none.
  """
  @spec contents_headings(Book.t(), [Chapter.t()], 0..6) ::
          %{optional(String.t()) => [{pos_integer(), String.t()}]}
  def contents_headings(_book, _entries, 0), do: %{}
  def contents_headings(_book, [], _depth), do: %{}

  def contents_headings(book, entries, depth) when depth in 1..6 do
    ids = Enum.map(entries, & &1.uuid)

    repo().all(
      from(c in Chapter,
        where: c.book_uuid == ^book.uuid and is_nil(c.trashed_at) and c.uuid in ^ids,
        select: {c.uuid, c.content}
      )
    )
    |> Map.new(fn {id, content} ->
      # A figure that starts a line would otherwise swallow the next heading.
      source = if is_binary(content), do: Figures.separate(content), else: ""
      {:ok, doc} = MDEx.parse_document(source)

      {id,
       for(
         %MDEx.Heading{level: level, nodes: nodes} <- doc.nodes,
         level <= depth,
         do: {level, Enum.map_join(nodes, &heading_text/1)}
       )}
    end)
  end

  defp heading_text(%{literal: text}) when is_binary(text), do: text
  defp heading_text(%{nodes: nodes}), do: Enum.map_join(nodes, &heading_text/1)
  defp heading_text(_), do: " "

  @doc "The chapter's text as the editor gets it: Markdown without block markers."
  @spec markdown(Chapter.t()) :: String.t()
  def markdown(%Chapter{content: content}), do: content_markdown(content)

  # ── Chapters ───────────────────────────────────────────────────────

  @doc "A changeset for the chapter title form."
  @spec change_chapter(Chapter.t(), map()) :: Ecto.Changeset.t()
  def change_chapter(%Chapter{} = chapter, attrs \\ %{}), do: Chapter.changeset(chapter, attrs)

  @doc "Adds an empty chapter at the end of the book."
  @spec create_chapter(Books.scope(), Book.t(), map()) ::
          {:ok, Chapter.t()} | {:error, :unauthorized | Ecto.Changeset.t()}
  def create_chapter(scope, %Book{} = book, attrs) do
    with_order_lock(scope, book, fn ->
      last =
        repo().one(from(c in Chapter, where: c.book_uuid == ^book.uuid, select: max(c.position)))

      %Chapter{
        book_uuid: book.uuid,
        content: "",
        position: (last || 0) + 1,
        updated_by_uuid: Books.user_uuid(scope)
      }
      |> Chapter.changeset(attrs)
      |> repo().insert()
    end)
  end

  @doc "Changes a chapter's title."
  @spec rename_chapter(Books.scope(), Book.t(), Chapter.t(), map()) ::
          {:ok, Chapter.t()} | {:error, :unauthorized | :not_found | Ecto.Changeset.t()}
  def rename_chapter(scope, %Book{} = book, %Chapter{} = chapter, attrs) do
    with :ok <- belongs(book, chapter),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, current} <- fetch_chapter(book, chapter.uuid) do
      current |> Chapter.changeset(attrs) |> repo().update() |> touching(book)
    end
  end

  @doc """
  Puts the book's chapters in the order of `uuids`.

  The list must name every live chapter of the book exactly once; anything
  else is `{:error, :invalid_order}` and changes nothing.
  """
  @spec reorder_chapters(Books.scope(), Book.t(), term()) ::
          :ok | {:error, :unauthorized | :invalid_order}
  def reorder_chapters(scope, %Book{} = book, uuids) do
    result =
      with_order_lock(scope, book, fn ->
        with {:ok, order} <- cast_order(book, uuids), do: write_order(book, order)
      end)

    with {:ok, :ok} <- result, do: :ok
  end

  @doc """
  Moves a live chapter one place from its current position. The order is read
  under the book's order lock, so a move made from an outdated page still
  moves the chapter one place in the order as it is now.
  """
  @spec move_chapter(Books.scope(), Book.t(), String.t(), String.t()) ::
          :ok | {:error, :unauthorized | :invalid_order}
  def move_chapter(scope, %Book{} = book, uuid, direction) when direction in ["up", "down"] do
    result = with_order_lock(scope, book, fn -> move_in_order(book, uuid, direction) end)
    with {:ok, :ok} <- result, do: :ok
  end

  def move_chapter(_scope, _book, _uuid, _direction), do: {:error, :invalid_order}

  defp move_in_order(book, uuid, direction) do
    order = live_order(book)

    case Enum.find_index(order, &(&1 == uuid)) do
      nil ->
        {:error, :invalid_order}

      index ->
        offset = if direction == "up", do: -1, else: 1
        target = min(max(index + offset, 0), length(order) - 1)
        write_order(book, order |> List.delete_at(index) |> List.insert_at(target, uuid))
    end
  end

  @doc "Moves a chapter to the trash. Its text and history are kept."
  @spec trash_chapter(Books.scope(), Book.t(), Chapter.t()) ::
          {:ok, Chapter.t()} | {:error, :unauthorized | :not_found | Ecto.Changeset.t()}
  def trash_chapter(scope, book, chapter),
    do: set_trashed(scope, book, chapter, DateTime.utc_now())

  @doc "Takes a chapter out of the trash; it returns to its old position."
  @spec restore_chapter(Books.scope(), Book.t(), Chapter.t()) ::
          {:ok, Chapter.t()} | {:error, :unauthorized | :not_found | Ecto.Changeset.t()}
  def restore_chapter(scope, book, chapter), do: set_trashed(scope, book, chapter, nil)

  # ── Text ───────────────────────────────────────────────────────────

  @doc """
  Saves the editor's Markdown as the chapter's text.

  Answers `{:ok, chapter}` with the stored chapter. Its `revision` is one
  higher than before when a revision was written, and unchanged when the text
  was the same as what is stored.

  ## Options

    * `:base_revision` - the revision the editor loaded. Defaults to
      `chapter.revision`. If the stored chapter is at another revision the
      save is `{:error, :stale}`.
    * `:note` - a one-line note that marks this revision as a named version.

  ## Errors

    * `:unauthorized` - the user may not write to the book
    * `:not_found` - the chapter is not the book's, or is gone
    * `:stale` - someone saved the chapter since the editor loaded it
    * `:not_text` - the text is not valid UTF-8 or holds a NUL byte
    * `:too_large` - the text is over the size limit
    * `:generated_page` - the item is generated and holds no text
  """
  @spec save_chapter(Books.scope(), Book.t(), Chapter.t(), String.t(), keyword()) ::
          {:ok, Chapter.t()}
          | {:error,
             :unauthorized | :not_found | :stale | :not_text | :too_large | :generated_page}
  def save_chapter(scope, %Book{} = book, %Chapter{} = chapter, markdown, opts \\ []) do
    base = Keyword.get(opts, :base_revision, chapter.revision)

    with :ok <- validate_text(markdown),
         {:ok, current} <- current(scope, book, chapter, base) do
      content = current.content |> Blocks.parse() |> Blocks.attach(markdown) |> Blocks.dump()

      if content == current.content do
        {:ok, current}
      else
        write(book, current, content, Books.user_uuid(scope), note(opts))
      end
    end
  end

  @doc """
  Makes an earlier revision the chapter's text again, as a new revision.
  History is not rewritten, and the blocks get back the IDs they had then.

  Takes `:base_revision` and `:note` like `save_chapter/5`.
  """
  @spec restore_revision(Books.scope(), Book.t(), Chapter.t(), integer(), keyword()) ::
          {:ok, Chapter.t()} | {:error, :unauthorized | :not_found | :stale | :generated_page}
  def restore_revision(scope, %Book{} = book, %Chapter{} = chapter, number, opts \\ []) do
    base = Keyword.get(opts, :base_revision, chapter.revision)

    with {:ok, current} <- current(scope, book, chapter, base),
         {:ok, revision} <- fetch_revision(current, number) do
      if revision.content == current.content do
        {:ok, current}
      else
        write(book, current, revision.content, Books.user_uuid(scope), note(opts))
      end
    end
  end

  # ── History ────────────────────────────────────────────────────────

  @doc """
  The chapter's revisions, newest first, **without their text**.

  ## Options

    * `:limit` (default 50) and `:offset` (default 0)
    * `:named` - `true` lists only revisions that carry a note
  """
  @spec list_revisions(Chapter.t(), keyword()) :: [ChapterRevision.t()]
  def list_revisions(%Chapter{uuid: chapter_uuid}, opts \\ []) do
    query =
      from(r in ChapterRevision,
        where: r.chapter_uuid == ^chapter_uuid,
        order_by: [desc: r.number],
        limit: ^Keyword.get(opts, :limit, 50),
        offset: ^Keyword.get(opts, :offset, 0),
        select: struct(r, ^@revision_list_fields)
      )

    query =
      if Keyword.get(opts, :named, false), do: where(query, [r], not is_nil(r.note)), else: query

    repo().all(query)
  end

  @doc "One revision of the chapter, with its text."
  @spec fetch_revision(Chapter.t(), term()) :: {:ok, ChapterRevision.t()} | {:error, :not_found}
  def fetch_revision(%Chapter{uuid: chapter_uuid}, number) when is_integer(number) do
    case repo().get_by(ChapterRevision, chapter_uuid: chapter_uuid, number: number) do
      nil -> {:error, :not_found}
      revision -> {:ok, revision}
    end
  end

  def fetch_revision(%Chapter{}, _number), do: {:error, :not_found}

  @doc """
  What changed in the chapter between two revisions, block by block
  (`PhoenixKitBooks.Diff.chapters/2`). Revision `0` is the empty chapter.
  """
  @spec diff(Chapter.t(), integer(), integer()) :: {:ok, [Diff.Change.t()]} | {:error, :not_found}
  def diff(%Chapter{} = chapter, from, to) do
    with {:ok, old} <- revision_content(chapter, from),
         {:ok, new} <- revision_content(chapter, to) do
      {:ok, Diff.chapters(old, new)}
    end
  end

  # ── Internals ──────────────────────────────────────────────────────

  defp content_markdown(content), do: (content || "") |> Blocks.parse() |> Blocks.to_markdown()

  defp revision_content(_chapter, 0), do: {:ok, ""}

  defp revision_content(chapter, number) do
    with {:ok, revision} <- fetch_revision(chapter, number), do: {:ok, revision.content}
  end

  defp belongs(%Book{uuid: uuid}, %Chapter{book_uuid: uuid}), do: :ok
  defp belongs(_book, _chapter), do: {:error, :not_found}

  @doc "Whether `markdown` is text a chapter or a draft may hold."
  @spec validate_text(term()) :: :ok | {:error, :too_large | :not_text}
  def validate_text(markdown) when is_binary(markdown) do
    cond do
      byte_size(markdown) > @max_bytes -> {:error, :too_large}
      not String.valid?(markdown) or String.contains?(markdown, <<0>>) -> {:error, :not_text}
      true -> :ok
    end
  end

  def validate_text(_), do: {:error, :not_text}

  # The chapter as the database has it now, once the caller may write to it
  # and it is still at the revision they started from.
  defp current(scope, book, chapter, base) do
    with :ok <- belongs(book, chapter),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, current} <- fetch_chapter(book, chapter.uuid),
         :ok <- Chapter.writable(current) do
      if current.revision == base, do: {:ok, current}, else: {:error, :stale}
    end
  end

  defp note(opts) do
    case opts |> Keyword.get(:note) |> to_string() |> String.trim() do
      "" -> nil
      note -> String.slice(note, 0, @max_note_length)
    end
  end

  # The revision check is in the UPDATE's WHERE, so two saves from the same
  # revision cannot both land, whichever node each runs on.
  defp write(book, %Chapter{} = current, content, user_uuid, note) do
    number = current.revision + 1
    blocks = Blocks.parse(content)
    words = Enum.reduce(blocks, 0, fn block, sum -> sum + count_words(block.text) end)
    now = DateTime.utc_now()

    chapter_query =
      from(c in Chapter,
        where: c.uuid == ^current.uuid and c.revision == ^current.revision,
        select: c
      )

    changes = [
      content: content,
      revision: number,
      word_count: words,
      character_count: Blocks.character_count(blocks),
      updated_by_uuid: user_uuid,
      updated_at: now
    ]

    revision = %ChapterRevision{
      chapter_uuid: current.uuid,
      number: number,
      content: content,
      word_count: words,
      note: note,
      author_uuid: user_uuid
    }

    repo().transaction(fn ->
      with {1, [chapter]} <- repo().update_all(chapter_query, set: changes),
           # Two saves that both passed the check race here: the loser's
           # revision number is taken, and its transaction rolls back.
           {:ok, _revision} <- insert_revision(revision) do
        repo().update_all(from(b in Book, where: b.uuid == ^book.uuid), set: [updated_at: now])
        chapter
      else
        _ -> repo().rollback(:stale)
      end
    end)
  end

  defp insert_revision(revision) do
    revision
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint([:chapter_uuid, :number])
    |> repo().insert()
  end

  # Markdown syntax standing alone (`#`, `-`, `>`, `***`) is not a word.
  # Nor is a figure's tag; its caption is.
  defp count_words(text) do
    text
    |> PhoenixKitBooks.Figures.prose()
    |> String.split()
    |> Enum.count(&String.match?(&1, ~r/[\p{L}\p{N}]/u))
  end

  defp set_trashed(scope, %Book{} = book, %Chapter{} = chapter, value) do
    with_order_lock(scope, book, fn ->
      with :ok <- belongs(book, chapter),
           {:ok, current} <- fetch_chapter(book, chapter.uuid, include_trashed: true) do
        current
        |> Ecto.Changeset.change(trashed_at: value)
        |> Chapter.unique_page()
        |> repo().update()
      end
    end)
  end

  # A separate lock for list operations lets text saves keep their existing
  # chapter-then-book row lock order. PostgreSQL releases it at transaction end.
  defp with_order_lock(scope, book, operation) do
    repo().transaction(fn ->
      repo().query!("SELECT pg_advisory_xact_lock(hashtextextended($1::text, 0))", [
        "phoenix_kit_books:order:" <> book.uuid
      ])

      with :ok <- Books.authorize(scope, book, :write),
           {:ok, result} <- operation.() do
        touch(book)
        result
      else
        {:error, reason} -> repo().rollback(reason)
      end
    end)
  end

  defp live_order(book) do
    repo().all(
      from(c in Chapter,
        where: c.book_uuid == ^book.uuid and is_nil(c.trashed_at),
        order_by: [asc: c.position, asc: c.inserted_at, asc: c.uuid],
        select: c.uuid
      )
    )
  end

  defp write_order(book, uuids) do
    uuids
    |> Enum.with_index(1)
    |> Enum.each(fn {uuid, position} ->
      repo().update_all(
        from(c in Chapter, where: c.uuid == ^uuid and c.book_uuid == ^book.uuid),
        set: [position: position]
      )
    end)

    {:ok, :ok}
  end

  defp cast_order(book, uuids) when is_list(uuids) do
    current = live_order(book)

    cast = Enum.map(uuids, &Books.cast_uuid/1)

    with true <- Enum.all?(cast, &match?({:ok, _}, &1)),
         uuids = Enum.map(cast, &elem(&1, 1)),
         true <- Enum.sort(uuids) == Enum.sort(current) do
      {:ok, uuids}
    else
      _ -> {:error, :invalid_order}
    end
  end

  defp cast_order(_book, _uuids), do: {:error, :invalid_order}

  # A change to a chapter is a change to its book: the books list sorts by it.
  defp touching({:ok, _} = result, book) do
    touch(book)
    result
  end

  defp touching(result, _book), do: result

  defp touch(%Book{uuid: uuid}) do
    repo().update_all(from(b in Book, where: b.uuid == ^uuid),
      set: [updated_at: DateTime.utc_now()]
    )
  end
end
