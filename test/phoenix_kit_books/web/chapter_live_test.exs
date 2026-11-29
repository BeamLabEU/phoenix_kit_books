defmodule PhoenixKitBooks.Web.ChapterLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKitBooks.{Books, Chapters, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo
  alias PhoenixKitBooks.Web.ChapterLive

  @text "# The First Press\n\nGutenberg's first press stood in Mainz.\n"

  setup %{conn: conn} do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => "Mainz"})

    %{conn: put_test_scope(conn, scope), scope: scope, book: book, chapter: chapter}
  end

  defp path(book, chapter), do: Paths.chapter(book.uuid, chapter.uuid)

  defp stored(book, chapter) do
    {:ok, chapter} = Chapters.fetch_chapter(book, chapter.uuid)
    chapter
  end

  defp viewer(conn, book) do
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
    put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))
  end

  # What Leaf's browser half does: report the text while typing, and answer
  # a Save with everything typed so far.
  defp type(view, chapter, markdown) do
    send(
      view.pid,
      {:leaf_changed, %{editor_id: ChapterLive.editor_id(chapter), markdown: markdown}}
    )

    render(view)
  end

  defp press_save(view, chapter, markdown, note \\ "") do
    view |> form("#save-chapter-form", save: %{note: note}) |> render_submit()
    %{ref: ref} = :sys.get_state(view.pid).socket.assigns.pending

    send(
      view.pid,
      {:leaf_flushed, %{editor_id: ChapterLive.editor_id(chapter), ref: ref, markdown: markdown}}
    )

    render(view)
  end

  describe "opening a chapter" do
    test "shows the editor with the chapter's text and no block markers", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, _} = Chapters.save_chapter(scope, book, chapter, @text)

      {:ok, view, html} = live(conn, path(book, chapter))

      assert has_element?(view, "#" <> ChapterLive.editor_id(chapter))
      assert html =~ "Gutenberg"
      refute html =~ "&lt;!--b:"
      refute html =~ "<!--b:"
      assert html =~ "Revision 1"
    end

    test "a new chapter is not saved yet", %{conn: conn, book: book, chapter: chapter} do
      {:ok, _view, html} = live(conn, path(book, chapter))
      assert html =~ "Not saved yet"
    end

    test "a stranger is sent back to the list", %{conn: conn, book: book, chapter: chapter} do
      user = user_fixture()
      conn = put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))

      assert {:error, {:live_redirect, %{to: to}}} = live(conn, path(book, chapter))
      assert to == Paths.index()
    end

    test "so is anyone asking for a chapter of another book", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, elsewhere} = Books.create_book(scope, %{"title" => "Elsewhere"})

      assert {:error, {:live_redirect, _}} =
               live(conn, Paths.chapter(elsewhere.uuid, chapter.uuid))

      assert {:error, {:live_redirect, _}} = live(conn, Paths.chapter(book.uuid, "nope"))
    end

    test "a viewer gets a read-only editor and no Save", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx

      {:ok, view, _html} = live(viewer(conn, book), path(book, chapter))

      assert has_element?(view, "#" <> ChapterLive.editor_id(chapter))
      refute has_element?(view, "#save-chapter-form")
    end

    test "the book page links to the editor", %{conn: conn, book: book, chapter: chapter} do
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))
      assert has_element?(view, ~s|a[href="#{path(book, chapter)}"]|)
    end
  end

  describe "typing" do
    test "writes nothing, and marks the page as unsaved", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      assert type(view, chapter, @text) =~ "Unsaved changes"
      assert stored(book, chapter).revision == 0
    end

    test "a report from an editor of another chapter is ignored", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      send(view.pid, {:leaf_changed, %{editor_id: "chapter-editor-other", markdown: "x"}})
      refute render(view) =~ "Unsaved changes"
    end

    test "other messages of the editor's do not take the page down", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      send(view.pid, {:leaf_mode_changed, %{editor_id: "x", mode: :markdown}})
      send(view.pid, {:leaf_flushed, %{editor_id: "x", ref: "old", markdown: "x"}})
      assert render(view) =~ "Not saved yet"
    end
  end

  describe "Save" do
    test "writes a revision with the note and says so", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))
      type(view, chapter, @text)

      html = press_save(view, chapter, @text, "First draft")

      assert html =~ "Saved as revision 1."
      refute html =~ "Unsaved changes"

      saved = stored(book, chapter)
      assert saved.revision == 1
      assert Chapters.markdown(saved) == @text
      assert [%{number: 1, note: "First draft"}] = Chapters.list_revisions(saved)

      assert_activity_logged("chapter.saved",
        resource_uuid: chapter.uuid,
        actor_uuid: scope.user.uuid,
        metadata_has: %{"revision" => 1, "book_uuid" => book.uuid}
      )
    end

    test "saves what the editor answers with, not only what it last reported", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))
      type(view, chapter, "Half a sent")

      press_save(view, chapter, "Half a sentence, finished.\n")

      assert Chapters.markdown(stored(book, chapter)) == "Half a sentence, finished.\n"
    end

    test "saves the last reported text when the editor never answers", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))
      type(view, chapter, @text)

      view |> form("#save-chapter-form", save: %{note: ""}) |> render_submit()
      %{ref: ref} = :sys.get_state(view.pid).socket.assigns.pending
      send(view.pid, {:flush_timeout, ref})

      assert render(view) =~ "Saved as revision 1."
      assert Chapters.markdown(stored(book, chapter)) == @text
    end

    test "an unchanged chapter writes no revision", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, _} = Chapters.save_chapter(scope, book, chapter, @text)
      {:ok, view, _html} = live(conn, path(book, chapter))

      assert press_save(view, chapter, @text) =~ "Nothing has changed"
      assert stored(book, chapter).revision == 1
    end

    test "two saves in a row build on each other", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      press_save(view, chapter, @text)
      html = press_save(view, chapter, @text <> "\nPaper came from mills up the Rhine.\n")

      assert html =~ "Saved as revision 2."
      assert stored(book, chapter).revision == 2
    end

    test "is refused when someone else saved first, and their version can be loaded", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))
      {:ok, _} = Chapters.save_chapter(scope, book, chapter, "Theirs.\n")

      html = press_save(view, chapter, "Mine.\n")

      assert html =~ "chapter-conflict"
      assert Chapters.markdown(stored(book, chapter)) == "Theirs.\n"

      html = view |> element("button[phx-click=load_latest]") |> render_click()
      refute html =~ "chapter-conflict"
      assert html =~ "Revision 1"

      assert press_save(view, chapter, "Theirs, and mine.\n") =~ "Saved as revision 2."
    end

    test "a save by someone else is announced while the page is open", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      PhoenixKitBooks.Events.chapter_saved(book.uuid, chapter.uuid, 1)

      assert render(view) =~ "chapter-conflict"
    end

    test "a viewer's hand-made save writes nothing", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(viewer(conn, book), path(book, chapter))

      render_submit(view, "save", %{"save" => %{"note" => ""}})

      assert :sys.get_state(view.pid).socket.assigns.pending == nil
      assert stored(book, chapter).revision == 0
    end
  end
end
