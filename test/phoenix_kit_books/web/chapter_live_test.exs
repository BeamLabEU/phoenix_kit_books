defmodule PhoenixKitBooks.Web.ChapterLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKit.Users.Auth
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

  defp flush(view, chapter, markdown, action) do
    view |> element("button[phx-click=#{action}]") |> render_click()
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
      assert html =~ "Based on revision 1"
    end

    test "a new chapter is not saved yet", %{conn: conn, book: book, chapter: chapter} do
      {:ok, _view, html} = live(conn, path(book, chapter))
      assert html =~ "Based on revision 0"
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
      refute has_element?(view, "#save-draft")
    end

    test "the book page links to the editor", %{conn: conn, book: book, chapter: chapter} do
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))
      assert has_element?(view, ~s|a[href="#{path(book, chapter)}"]|)
    end
  end

  describe "appearance" do
    defp choose(view, values) do
      view |> form("#appearance-form", appearance: values) |> render_change()
    end

    # What the editor was given: Leaf's own CSS holds sizes too, so the page
    # text cannot be searched for one.
    defp shown(html) do
      [_, json] = Regex.run(~r/data-appearance="([^"]*)"/, html)
      json |> String.replace("&quot;", "\"") |> Jason.decode!()
    end

    defp stored_appearance(scope) do
      Auth.get_user(scope.user.uuid).custom_fields["books_writing_appearance"]
    end

    test "the panel is closed until asked for", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      refute has_element?(view, "#appearance-form")
      view |> element("#toggle-appearance") |> render_click()
      assert has_element?(view, "#appearance-form")
      view |> element("#toggle-appearance") |> render_click()
      refute has_element?(view, "#appearance-form")
    end

    test "a choice reaches the editor, is stored for the person and is there next time", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, view, html} = live(conn, path(book, chapter))
      assert shown(html) == %{}

      view |> element("#toggle-appearance") |> render_click()
      html = choose(view, %{font: "serif", size: "18", width: "medium"})

      assert %{"font_size" => "18px", "column_width" => "68ch", "font_family" => family} =
               shown(html)

      assert family =~ "serif"

      assert stored_appearance(scope) == %{
               "font" => "serif",
               "size" => "18",
               "width" => "medium"
             }

      {:ok, _view, reopened} = live(conn, path(book, chapter))
      assert shown(reopened)["font_size"] == "18px"
    end

    test "it follows the person into another chapter", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, other} = Chapters.create_chapter(scope, book, %{"title" => "Strasbourg"})
      {:ok, view, _html} = live(conn, path(book, chapter))

      view |> element("#toggle-appearance") |> render_click()
      choose(view, %{size: "22"})

      {:ok, _view, html} = live(conn, path(book, other))
      assert shown(html) == %{"font_size" => "22px"}
    end

    test "choosing does not touch the person's other custom fields", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      user = Auth.get_user(scope.user.uuid)

      {:ok, _} =
        Auth.merge_user_custom_fields(user, %{"start_page" => "/x"},
          ensure_definitions: false,
          broadcast: false
        )

      {:ok, view, _html} = live(conn, path(book, chapter))
      view |> element("#toggle-appearance") |> render_click()
      choose(view, %{size: "16"})

      fields = Auth.get_user(scope.user.uuid).custom_fields
      assert fields["start_page"] == "/x"
      assert fields["books_writing_appearance"] == %{"size" => "16"}
    end

    test "a hand-made value is not stored and does not reach the page", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      html =
        render_hook(view, "set_appearance", %{
          "appearance" => %{"font" => "x; } body { display: none", "size" => "999"}
        })

      assert shown(html) == %{}
      assert stored_appearance(scope) == %{}
    end

    test "Reset returns to the editor's own look", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      view |> element("#toggle-appearance") |> render_click()
      assert shown(choose(view, %{size: "24"})) == %{"font_size" => "24px"}

      html = view |> element("#reset-appearance") |> render_click()
      assert shown(html) == %{}
      refute has_element?(view, "#reset-appearance")
      assert stored_appearance(scope) == %{}
    end

    test "a viewer may choose how the text looks to them", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(viewer(conn, book), path(book, chapter))

      view |> element("#toggle-appearance") |> render_click()
      assert shown(choose(view, %{spacing: "2.0"})) == %{"line_height" => "2.0"}
    end
  end

  describe "typing" do
    test "autosaves privately and restores the draft on reopening", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      assert type(view, chapter, @text) =~ "All changes saved"
      {:ok, _, reopened} = live(conn, path(book, chapter))
      assert reopened =~ "Gutenberg"
      {:ok, _, readonly} = live(viewer(conn, book), path(book, chapter))
      refute readonly =~ "Gutenberg"
      assert stored(book, chapter).revision == 0
    end

    test "an autosave tells the editor which text was stored", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      command = "leaf-command:" <> ChapterLive.editor_id(chapter)

      send(
        view.pid,
        {:leaf_changed, %{editor_id: ChapterLive.editor_id(chapter), markdown: "Stored text.\n"}}
      )

      assert_push_event(view, ^command, %{
        action: "mark_saved",
        content: "Stored text.\n"
      })
    end

    test "a refused draft write does not mark the editor's text as saved", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))

      send(
        view.pid,
        {:leaf_changed, %{editor_id: ChapterLive.editor_id(chapter), markdown: "a" <> <<0>>}}
      )

      # `refute_push_event/3` takes a literal event name; this one carries a UUID.
      refute_receive {_ref, {:push_event, "leaf-command:" <> _, %{action: "mark_saved"}}}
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
      assert render(view) =~ "Based on revision 0"
    end
  end

  describe "Save" do
    test "draft saves accumulate until the author reviews and confirms", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _} = live(conn, path(book, chapter))
      flush(view, chapter, "First line.", "save")
      latest = @text <> "\nSecond paragraph.\n"
      html = flush(view, chapter, latest, "review")
      assert html =~ "Second paragraph."
      assert html =~ "Changes against revision 0"
      assert stored(book, chapter).revision == 0
      form(view, "#create-revision-form", save: %{note: "Ready for review"}) |> render_submit()
      saved = stored(book, chapter)
      assert Chapters.markdown(saved) == latest
      assert [%{number: 1, note: "Ready for review"}] = Chapters.list_revisions(saved)
      assert_activity_logged("chapter.saved", resource_uuid: chapter.uuid)
      assert flush(view, chapter, latest, "review") =~ "Nothing has changed"
    end

    test "a stale review keeps the private draft and requires a new comparison", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, view, _} = live(conn, path(book, chapter))
      flush(view, chapter, "Mine.", "review")
      {:ok, _} = Chapters.save_chapter(scope, book, chapter, "Theirs.")
      form(view, "#create-revision-form", save: %{note: "Draft"}) |> render_submit()
      refute has_element?(view, "#create-revision-form")
      assert Chapters.markdown(stored(book, chapter)) == "Theirs.\n"
      html = flush(view, chapter, "Mine.", "review")
      assert html =~ "Changes against revision 1"
      assert html =~ "Theirs."
      assert html =~ "Mine."
    end

    test "a timed-out review ignores the late flush", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _} = live(conn, path(book, chapter))
      type(view, chapter, @text)
      view |> element("#review-revision") |> render_click()
      %{ref: ref} = :sys.get_state(view.pid).socket.assigns.pending
      send(view.pid, {:flush_timeout, ref})
      assert render(view) =~ "The editor did not respond in time."

      send(
        view.pid,
        {:leaf_flushed, %{editor_id: ChapterLive.editor_id(chapter), ref: ref, markdown: "late"}}
      )

      render(view)
      refute has_element?(view, "#create-revision-form")
      assert stored(book, chapter).revision == 0
    end

    test "editors keep independent working copies across another author's commit", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      other = user_fixture()
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: other.uuid, role: "editor"})
      other_conn = put_test_scope(conn, fake_scope(user_uuid: other.uuid, email: other.email))
      {:ok, author, _} = live(conn, path(book, chapter))
      {:ok, editor, _} = live(other_conn, path(book, chapter))
      type(editor, chapter, "Private alternative.")
      flush(author, chapter, @text, "review")
      form(author, "#create-revision-form", save: %{note: "Opening"}) |> render_submit()
      {:ok, _, reopened} = live(other_conn, path(book, chapter))
      assert reopened =~ "Private alternative."
      assert reopened =~ "Based on revision 0"
      assert reopened =~ "chapter-conflict"
      assert Chapters.markdown(stored(book, chapter)) == @text
    end

    test "a second tab cannot overwrite a newer private draft", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, first, _} = live(conn, path(book, chapter))
      {:ok, second, _} = live(conn, path(book, chapter))
      type(first, chapter, "New draft")
      assert type(second, chapter, "Stale edit") =~ "Your draft changed in another tab"
      {:ok, _, reopened} = live(conn, path(book, chapter))
      assert reopened =~ "New draft"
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
