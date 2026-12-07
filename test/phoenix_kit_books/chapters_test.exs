defmodule PhoenixKitBooks.ChaptersTest do
  use PhoenixKitBooks.DataCase, async: true

  alias PhoenixKitBooks.{Blocks, Books, Chapters, LiveCase}
  alias PhoenixKitBooks.Schemas.{Chapter, ChapterRevision}

  @text """
  # The First Press

  Gutenberg's first press stood in Mainz, in a house near the river.

  Paper came from mills up the Rhine.
  """

  setup do
    author = LiveCase.fake_scope(user_uuid: LiveCase.user_fixture().uuid)
    other = LiveCase.fake_scope(user_uuid: LiveCase.user_fixture().uuid)
    {:ok, book} = Books.create_book(author, %{"title" => "Book"})
    {:ok, chapter} = Chapters.create_chapter(author, book, %{"title" => "One"})
    %{author: author, other: other, book: book, chapter: chapter}
  end

  defp ids(%Chapter{content: content}), do: content |> Blocks.parse() |> Enum.map(& &1.id)

  describe "contents headings" do
    test "a heading on the line after a figure stays a heading", %{book: book, chapter: chapter} do
      file = "0199c0de-0000-7000-8000-00000000000a"

      content =
        "<Figure file=\"#{file}\"/>\n# The Press\n\nA sentence.\n"

      chapter |> Ecto.Changeset.change(content: content) |> Repo.update!()

      assert Chapters.contents_headings(book, [chapter], 2) == %{
               chapter.uuid => [{1, "The Press"}]
             }

      assert Chapters.contents_headings(book, [], 2) == %{}
    end
  end

  describe "chapters" do
    test "a new chapter is empty, at revision 0, at the end", %{
      author: author,
      book: book,
      chapter: one
    } do
      assert %Chapter{content: "", revision: 0, position: 1, word_count: 0} = one
      {:ok, two} = Chapters.create_chapter(author, book, %{"title" => "Two"})
      assert two.position == 2

      assert [%Chapter{title: "One", content: nil}, %Chapter{title: "Two"}] =
               Chapters.list_chapters(book)
    end

    test "rename", %{author: author, book: book, chapter: chapter} do
      assert {:ok, %Chapter{title: "Mainz"}} =
               Chapters.rename_chapter(author, book, chapter, %{"title" => "Mainz"})

      assert {:error, %Ecto.Changeset{}} =
               Chapters.rename_chapter(author, book, chapter, %{"title" => ""})

      {:ok, _trashed} = Chapters.trash_chapter(author, book, chapter)

      assert {:error, :not_found} =
               Chapters.rename_chapter(author, book, chapter, %{"title" => "After trash"})
    end

    test "reorder needs exactly the book's live chapters", %{
      author: author,
      book: book,
      chapter: one
    } do
      {:ok, two} = Chapters.create_chapter(author, book, %{"title" => "Two"})
      {:ok, three} = Chapters.create_chapter(author, book, %{"title" => "Three"})

      assert :ok = Chapters.reorder_chapters(author, book, [three.uuid, one.uuid, two.uuid])
      assert ~w(Three One Two) == book |> Chapters.list_chapters() |> Enum.map(& &1.title)

      for bad <- [
            [one.uuid, two.uuid],
            [one.uuid, one.uuid, two.uuid],
            [one.uuid, two.uuid, "x"],
            "x",
            nil
          ] do
        assert Chapters.reorder_chapters(author, book, bad) == {:error, :invalid_order}
      end

      assert ~w(Three One Two) == book |> Chapters.list_chapters() |> Enum.map(& &1.title)
    end

    test "trash and restore", %{author: author, book: book, chapter: chapter} do
      assert {:ok, trashed} = Chapters.trash_chapter(author, book, chapter)
      assert Chapters.list_chapters(book) == []
      assert [%Chapter{}] = Chapters.list_chapters(book, trashed: true)
      assert Chapters.fetch_chapter(book, chapter.uuid) == {:error, :not_found}

      assert {:ok, _} = Chapters.restore_chapter(author, book, trashed)
      assert [%Chapter{}] = Chapters.list_chapters(book)
    end

    test "a chapter is reachable only through its own book", %{author: author, chapter: chapter} do
      {:ok, elsewhere} = Books.create_book(author, %{"title" => "Elsewhere"})

      assert Chapters.fetch_chapter(elsewhere, chapter.uuid) == {:error, :not_found}

      assert Chapters.rename_chapter(author, elsewhere, chapter, %{"title" => "X"}) ==
               {:error, :not_found}

      assert Chapters.save_chapter(author, elsewhere, chapter, "text") == {:error, :not_found}
      assert Chapters.fetch_chapter(elsewhere, "nope") == {:error, :not_found}
    end
  end

  describe "save_chapter/5" do
    test "stores the text under block markers and writes revision 1", %{
      author: author,
      book: book,
      chapter: chapter
    } do
      assert {:ok, %Chapter{revision: 1} = saved} =
               Chapters.save_chapter(author, book, chapter, @text)

      assert saved.content =~ "<!--b:"
      assert Chapters.markdown(saved) == @text
      assert saved.word_count == 22
      assert saved.updated_by_uuid == Books.user_uuid(author)
      assert length(ids(saved)) == 3

      assert [%ChapterRevision{number: 1, content: nil, note: nil} = revision] =
               Chapters.list_revisions(saved)

      assert revision.author_uuid == Books.user_uuid(author)
      assert {:ok, %ChapterRevision{content: content}} = Chapters.fetch_revision(saved, 1)
      assert content == saved.content
    end

    test "saving the same text again writes nothing", %{
      author: author,
      book: book,
      chapter: chapter
    } do
      {:ok, saved} = Chapters.save_chapter(author, book, chapter, @text)

      assert {:ok, %Chapter{revision: 1}} =
               Chapters.save_chapter(author, book, saved, Chapters.markdown(saved))

      assert [_only] = Chapters.list_revisions(saved)
    end

    test "an edit keeps the IDs of the blocks it did not replace", %{
      author: author,
      book: book,
      chapter: chapter
    } do
      {:ok, v1} = Chapters.save_chapter(author, book, chapter, @text)
      [heading, press, paper] = ids(v1)

      edited =
        String.replace(@text, "near the river", "near the cathedral") <> "\nA new paragraph.\n"

      {:ok, v2} = Chapters.save_chapter(author, book, v1, edited)

      assert v2.revision == 2
      assert [^heading, ^press, ^paper, added] = ids(v2)
      assert added not in [heading, press, paper]
    end

    test "a save from an old revision is stale and writes nothing", %{
      author: author,
      book: book,
      chapter: chapter
    } do
      {:ok, v1} = Chapters.save_chapter(author, book, chapter, @text)
      {:ok, v2} = Chapters.save_chapter(author, book, v1, @text <> "\nMore.\n")

      # A second editor still holding revision 1.
      assert Chapters.save_chapter(author, book, v1, @text <> "\nOther.\n") == {:error, :stale}
      assert Chapters.save_chapter(author, book, v2, "x", base_revision: 1) == {:error, :stale}

      {:ok, stored} = Chapters.fetch_chapter(book, chapter.uuid)
      assert stored.revision == 2
      assert stored.content == v2.content
    end

    test "a note marks a named version", %{author: author, book: book, chapter: chapter} do
      {:ok, v1} = Chapters.save_chapter(author, book, chapter, @text, note: "  First draft  ")
      {:ok, v2} = Chapters.save_chapter(author, book, v1, @text <> "\nMore.\n", note: "   ")

      assert [
               %ChapterRevision{number: 2, note: nil},
               %ChapterRevision{number: 1, note: "First draft"}
             ] =
               Chapters.list_revisions(v2)

      assert [%ChapterRevision{number: 1}] = Chapters.list_revisions(v2, named: true)
    end

    test "rejects text a chapter cannot hold", %{author: author, book: book, chapter: chapter} do
      assert Chapters.save_chapter(author, book, chapter, "a" <> <<0>> <> "b") ==
               {:error, :not_text}

      assert Chapters.save_chapter(author, book, chapter, <<255, 254>>) == {:error, :not_text}
      assert Chapters.save_chapter(author, book, chapter, nil) == {:error, :not_text}

      assert Chapters.save_chapter(author, book, chapter, String.duplicate("a", 2_000_001)) ==
               {:error, :too_large}
    end

    test "another user cannot save", %{other: other, book: book, chapter: chapter} do
      assert Chapters.save_chapter(other, book, chapter, @text) == {:error, :unauthorized}
      assert Chapters.save_chapter(nil, book, chapter, @text) == {:error, :unauthorized}
    end

    test "a save moves its book to the top of the list", %{
      author: author,
      book: book,
      chapter: chapter
    } do
      {:ok, newer} = Books.create_book(author, %{"title" => "Newer"})
      assert [%{uuid: first} | _] = Books.list_books(author)
      assert first == newer.uuid

      {:ok, _} = Chapters.save_chapter(author, book, chapter, @text)
      assert [%{uuid: first} | _] = Books.list_books(author)
      assert first == book.uuid
    end
  end

  describe "history" do
    setup %{author: author, book: book, chapter: chapter} do
      {:ok, v1} = Chapters.save_chapter(author, book, chapter, @text)

      {:ok, v2} =
        Chapters.save_chapter(author, book, v1, String.replace(@text, "river", "cathedral"))

      %{v1: v1, v2: v2}
    end

    test "diff/3 compares two revisions by block", %{v2: v2} do
      assert {:ok, changes} = Chapters.diff(v2, 1, 2)
      assert Enum.map(changes, & &1.op) == [:unchanged, :edited, :unchanged]
      assert {:del, "river."} in Enum.at(changes, 1).words

      assert {:ok, from_empty} = Chapters.diff(v2, 0, 1)
      assert Enum.map(from_empty, & &1.op) == [:added, :added, :added]

      assert Chapters.diff(v2, 1, 99) == {:error, :not_found}
    end

    test "restore_revision/5 writes the old text as a new revision, with its old IDs", %{
      author: author,
      book: book,
      v1: v1,
      v2: v2
    } do
      assert {:ok, %Chapter{revision: 3} = v3} = Chapters.restore_revision(author, book, v2, 1)
      assert v3.content == v1.content
      assert ids(v3) == ids(v1)
      assert [3, 2, 1] == v3 |> Chapters.list_revisions() |> Enum.map(& &1.number)
    end

    test "restoring the current text writes nothing", %{author: author, book: book, v2: v2} do
      assert {:ok, %Chapter{revision: 2}} = Chapters.restore_revision(author, book, v2, 2)
    end

    test "restore checks the revision, the caller and the number", %{
      author: author,
      other: other,
      book: book,
      v1: v1,
      v2: v2
    } do
      assert Chapters.restore_revision(author, book, v1, 1) == {:error, :stale}
      assert Chapters.restore_revision(other, book, v2, 1) == {:error, :unauthorized}
      assert Chapters.restore_revision(author, book, v2, 42) == {:error, :not_found}
      assert Chapters.restore_revision(author, book, v2, "1") == {:error, :not_found}
    end

    test "list_revisions/2 pages", %{v2: v2} do
      assert [%ChapterRevision{number: 2}] = Chapters.list_revisions(v2, limit: 1)
      assert [%ChapterRevision{number: 1}] = Chapters.list_revisions(v2, limit: 1, offset: 1)
    end
  end
end
