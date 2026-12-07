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

  describe "figures" do
    alias PhoenixKit.Modules.Storage.File
    alias PhoenixKitBooks.{Figures, Galleries}

    # The media browser reads the person's preferences, so the scope carries
    # a real user row.
    setup %{conn: conn} do
      user = user_fixture()
      scope = fake_scope(user: user)
      {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
      {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => "Mainz"})
      %{conn: put_test_scope(conn, scope), scope: scope, book: book, chapter: chapter}
    end

    defp image(book, scope, name) do
      {:ok, library} = Galleries.library(scope, book, create: true)

      Repo.insert!(%File{
        library_uuid: library.uuid,
        original_file_name: name,
        file_name: name,
        mime_type: "image/png",
        file_type: "image",
        ext: "png",
        file_checksum: String.duplicate("a", 64),
        user_file_checksum: Ecto.UUID.generate(),
        size: 130,
        user_uuid: Books.user_uuid(scope),
        status: "active"
      })
    end

    defp press_figure(view, chapter, selection) do
      send(
        view.pid,
        {:leaf_toolbar_action,
         %{
           editor_id: ChapterLive.editor_id(chapter),
           id: "figure",
           selection:
             Map.merge(%{text: "", range: nil, markdown: "", bookmark: "bm-1"}, selection)
         }}
      )

      render(view)
    end

    test "a writer's editor has the Figure button; a viewer's does not", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      {:ok, view, _html} = live(conn, path(book, chapter))
      assert has_element?(view, "[data-host-action=figure]")

      {:ok, view, _html} = live(viewer(conn, book), path(book, chapter))
      refute has_element?(view, "[data-host-action=figure]")
    end

    test "a figure in the text is drawn with its image, and only from this book", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      mine = image(book, scope, "Press.png")
      {:ok, other} = Books.create_book(scope, %{"title" => "Another"})
      foreign = image(other, scope, "Harbour.png")

      text =
        "Text.\n\n" <>
          Figures.build(%Figures{file: mine.uuid, caption: "The press"}) <>
          "\n\n" <> Figures.build(%Figures{file: foreign.uuid}) <> "\n"

      {:ok, _} = Chapters.save_chapter(scope, book, chapter, text)
      {:ok, view, _html} = live(conn, path(book, chapter))

      assert has_element?(view, "[data-leaf-tag=Figure] img[src*='#{mine.uuid}']")
      refute render(view) =~ ~r/<img[^>]+src="[^"]*#{foreign.uuid}/
    end

    test "picking an image and filling the details puts a figure at the caret", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      photo = image(book, scope, "Press.png")
      {:ok, view, _html} = live(conn, path(book, chapter))

      press_figure(view, chapter, %{})

      view
      |> element("#figure-picker [phx-click=click_file][phx-value-file-uuid='#{photo.uuid}']")
      |> render_click()

      view |> element("#figure-picker [phx-click=pick_confirm]") |> render_click()
      refute has_element?(view, "#figure-picker")
      assert has_element?(view, "#figure-image[src*='#{photo.uuid}']")

      view
      |> form("#figure-form",
        figure: %{caption: "The first press", alt: "A press", credit: "", place: "wide"}
      )
      |> render_submit()

      refute has_element?(view, "#figure-form")
      command = "leaf-command:" <> ChapterLive.editor_id(chapter)

      assert_push_event(view, ^command, %{
        action: "apply_bookmark",
        bookmark: "bm-1",
        markdown: markdown
      })

      assert {:ok, %Figures{caption: "The first press", alt: "A press", place: "wide"} = figure} =
               Figures.parse(markdown)

      assert figure.file == photo.uuid
      assert markdown =~ ~r/\A\n\n<Figure.*\n\n\z/s
    end

    test "the button on a selected figure edits that figure in place", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      photo = image(book, scope, "Press.png")
      tag = Figures.build(%Figures{file: photo.uuid, caption: "Old", place: "spread"})
      {:ok, view, _html} = live(conn, path(book, chapter))

      press_figure(view, chapter, %{markdown: tag, bookmark: "bm-2"})
      refute has_element?(view, "#figure-picker")
      assert has_element?(view, "#figure-caption", "Old")
      assert has_element?(view, "#figure-place option[value=spread][selected]")

      view
      |> form("#figure-form", figure: %{caption: "New", alt: "", credit: "", place: "spread"})
      |> render_submit()

      command = "leaf-command:" <> ChapterLive.editor_id(chapter)
      expected = Figures.build(%Figures{file: photo.uuid, caption: "New", place: "spread"})

      assert_push_event(view, ^command, %{
        action: "apply_bookmark",
        bookmark: "bm-2",
        markdown: ^expected
      })
    end

    test "saving a selected figure from another book changes nothing", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, other} = Books.create_book(scope, %{"title" => "Another"})
      foreign = image(other, scope, "Harbour.png")
      tag = Figures.build(%Figures{file: foreign.uuid, caption: "Old"})
      {:ok, view, _html} = live(conn, path(book, chapter))

      press_figure(view, chapter, %{markdown: tag, bookmark: "bm-foreign"})
      assert has_element?(view, "#figure-form")

      view
      |> form("#figure-form", figure: %{caption: "New", alt: "", credit: "", place: "inline"})
      |> render_submit()

      assert has_element?(view, "#figure-form")
      assert render(view) =~ "Choose an image from this book&#39;s media."
    end

    test "a writer downgraded to viewer while editing a figure cannot save it", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      photo = image(book, scope, "Press.png")
      editor = user_fixture()
      member = Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: editor.uuid, role: "editor"})
      editor_conn = put_test_scope(conn, fake_scope(user: editor))

      {:ok, view, _html} = live(editor_conn, path(book, chapter))
      tag = Figures.build(%Figures{file: photo.uuid, caption: "Old"})
      press_figure(view, chapter, %{markdown: tag, bookmark: "bm-demoted"})
      assert has_element?(view, "#figure-form")

      member |> Ecto.Changeset.change(role: "viewer") |> Repo.update!()

      view
      |> form("#figure-form", figure: %{caption: "New", alt: "", credit: "", place: "inline"})
      |> render_submit()

      assert render(view) =~ "You do not have permission to do that."
    end

    test "pasting a figure from this book resolves its image url on autosave", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      photo = image(book, scope, "Press.png")
      {:ok, view, _html} = live(conn, path(book, chapter))

      tag = Figures.build(%Figures{file: photo.uuid, caption: "Pasted"})
      type(view, chapter, tag <> "\n")

      assert :sys.get_state(view.pid).socket.assigns.figure_urls[photo.uuid] =~ photo.uuid
    end

    test "a file from another book cannot become a figure", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      {:ok, other} = Books.create_book(scope, %{"title" => "Another"})
      foreign = image(other, scope, "Harbour.png")
      {:ok, view, _html} = live(conn, path(book, chapter))

      press_figure(view, chapter, %{})

      send(
        view.pid,
        {PhoenixKitWeb.Components.MediaBrowser, "figure-picker", {:picked, [foreign.uuid]}}
      )

      assert render(view) =~ "Choose an image from this book&#39;s media."
      refute has_element?(view, "#figure-form")
    end

    test "a viewer who sends the button's message gets no dialog", ctx do
      %{conn: conn, book: book, chapter: chapter} = ctx
      user = user_fixture()
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
      {:ok, view, _html} = live(put_test_scope(conn, fake_scope(user: user)), path(book, chapter))

      press_figure(view, chapter, %{})
      refute has_element?(view, "#figure-picker")
      refute has_element?(view, "#figure-form")
    end

    test "cancelling forgets the bookmark; a text that moved on is reported", ctx do
      %{conn: conn, scope: scope, book: book, chapter: chapter} = ctx
      image(book, scope, "Press.png")
      {:ok, view, _html} = live(conn, path(book, chapter))
      command = "leaf-command:" <> ChapterLive.editor_id(chapter)

      press_figure(view, chapter, %{bookmark: "bm-3"})
      render_click(view, "figure_close")
      refute has_element?(view, "#figure-picker")
      assert_push_event(view, ^command, %{action: "discard_bookmark", bookmark: "bm-3"})

      send(
        view.pid,
        {:leaf_bookmark,
         %{editor_id: ChapterLive.editor_id(chapter), bookmark: "bm-4", status: :conflict}}
      )

      assert render(view) =~ "The text changed while the figure was open"
    end

    test "a figure's tag is not counted as words; its caption is", ctx do
      %{scope: scope, book: book, chapter: chapter} = ctx

      text =
        "One two.\n\n" <>
          Figures.build(%Figures{file: Ecto.UUID.generate(), alt: "x y z", caption: "three four"}) <>
          "\n"

      {:ok, saved} = Chapters.save_chapter(scope, book, chapter, text)
      assert saved.word_count == 4
    end
  end
end
