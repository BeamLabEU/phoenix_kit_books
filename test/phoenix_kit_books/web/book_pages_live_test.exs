defmodule PhoenixKitBooks.Web.BookPagesLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKitBooks.{Books, Chapters, Events, Formats, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    scope = fake_scope(user: user_fixture())
    {:ok, book} = Books.create_book(scope, %{title: "Presses"})
    %{scope: scope, book: book, conn: put_test_scope(conn, scope)}
  end

  defp chapter(scope, book, title, markdown) do
    {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => title})
    {:ok, chapter} = Chapters.save_chapter(scope, book, chapter, markdown)
    chapter
  end

  # Typesetting is quick, but not always within render_async's default wait
  # when the whole suite is running.
  defp typeset(view), do: render_async(view, 10_000)

  defp long(times), do: String.duplicate("Type was cast in lead and set by hand. ", times) <> "\n"

  test "the book's tabs lead to its pages", %{conn: conn, book: book} do
    {:ok, view, _} = live(conn, Paths.book(book.uuid))

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#book-tabs a", "Pages") |> render_click()

    assert to == Paths.pages(book.uuid)
  end

  test "a book without a PDF format is sent to its Formats tab", %{conn: conn, book: book} do
    {:ok, view, html} = live(conn, Paths.pages(book.uuid))

    assert html =~ "This book has no PDF format yet"
    assert has_element?(view, "#book-tabs a.tab-active", "Pages")
    assert has_element?(view, ~s|a[href="#{Paths.formats(book.uuid)}"]|, "Open Formats")
    refute has_element?(view, "#pages-bar")
  end

  test "the book is typeset and its first page shown", %{conn: conn, scope: scope, book: book} do
    {:ok, _} = Formats.create(scope, book, "pdf", %{})
    one = chapter(scope, book, "One", "First paragraph.\n")

    # The page answers at once and says what it is doing.
    assert conn |> get(Paths.pages(book.uuid)) |> html_response(200) =~ "Typesetting…"

    {:ok, view, _} = live(conn, Paths.pages(book.uuid))
    html = typeset(view)
    refute has_element?(view, "#pages-typesetting")
    assert has_element?(view, "#pages-count", "of 1 page")
    assert has_element?(view, "#page-1 svg")
    assert has_element?(view, "#page-1 rect[phx-value-id='#{one.uuid}'] title", "One")
    refute html =~ "pkb-block"
  end

  test "pages turn a spread at a time, and the address carries the page", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, format} = Formats.create(scope, book, "pdf", %{})
    chapter(scope, book, "One", long(700))

    {:ok, view, _} = live(conn, Paths.pages(book.uuid))
    typeset(view)

    # A first page stands alone on the right.
    assert has_element?(view, "#page-1")
    refute has_element?(view, "#page-2")
    assert has_element?(view, "#pages-previous[disabled]")

    view |> element("#pages-next") |> render_click()
    assert_patch(view, Paths.pages(book.uuid, format: format.uuid, page: 2))
    assert has_element?(view, "#page-2")
    assert has_element?(view, "#page-3")
    refute has_element?(view, "#page-1")

    view |> form("#pages-number", %{"page" => "1"}) |> render_submit()
    assert_patch(view, Paths.pages(book.uuid, format: format.uuid, page: 1))
    assert has_element?(view, "#page-1")

    # A number past the end is the last page.
    view |> form("#pages-number", %{"page" => "9999"}) |> render_submit()
    assert has_element?(view, "#pages-next[disabled]")
  end

  test "an address opens at its page, and a page the book lacks is the nearest", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, format} = Formats.create(scope, book, "pdf", %{"facing" => "false"})
    chapter(scope, book, "One", long(700))

    {:ok, view, _} = live(conn, Paths.pages(book.uuid, format: format.uuid, page: 2))
    typeset(view)
    assert has_element?(view, "#page-2")
    # Pages that do not face are shown one at a time.
    refute has_element?(view, "#page-3")

    {:ok, view, _} = live(conn, Paths.pages(book.uuid, format: format.uuid, page: "x"))
    typeset(view)
    assert has_element?(view, "#page-1")
  end

  test "choosing another format typesets the book for it", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, a5} = Formats.create(scope, book, "pdf", %{"name" => "Paperback"})
    {:ok, letter} = Formats.create(scope, book, "pdf", %{"name" => "Large", "size" => "letter"})
    {:ok, _} = Formats.create(scope, book, "epub", %{})
    chapter(scope, book, "One", "Text.\n")

    {:ok, view, _} = live(conn, Paths.pages(book.uuid))
    html = typeset(view)

    assert has_element?(view, "#pages-format option[selected][value='#{a5.uuid}']", "Paperback")
    assert has_element?(view, "#pages-format option", "Large · 215 × 279 mm")
    # An EPUB has no pages.
    formats = view |> element("#pages-format-select") |> render()
    assert length(Regex.scan(~r/<option/, formats)) == 2
    assert html =~ ~s|viewBox="0 0 419.5|

    view |> form("#pages-format", %{"format" => letter.uuid}) |> render_change()
    assert_patch(view, Paths.pages(book.uuid, format: letter.uuid))
    html = typeset(view)

    assert has_element?(view, "#pages-format option[selected][value='#{letter.uuid}']")
    assert html =~ ~s|viewBox="0 0 612|
  end

  test "a block leads to its chapter, and an ID the page did not draw leads nowhere", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, _} = Formats.create(scope, book, "pdf", %{})
    one = chapter(scope, book, "One", "First paragraph.\n")

    {:ok, view, _} = live(conn, Paths.pages(book.uuid))
    typeset(view)

    assert render_hook(view, "open", %{"id" => Ecto.UUID.generate()}) =~ "page-1"
    assert render_hook(view, "open", %{"id" => %{"not" => "an id"}}) =~ "page-1"

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#page-1 rect[phx-value-id='#{one.uuid}']") |> render_click()

    assert to == Paths.chapter(book.uuid, one.uuid)
  end

  test "a generated page leads to what it is made from", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, _} = Formats.create(scope, book, "pdf", %{})

    {:ok, title} =
      Chapters.create_chapter(scope, book, %{"title" => "Title", "kind" => "title_page"})

    {:ok, view, _} = live(conn, Paths.pages(book.uuid))
    typeset(view)

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#page-1 rect[phx-value-id='#{title.uuid}']") |> render_click()

    assert to == Paths.property_section(book.uuid, "title")
  end

  test "the pages follow the book when someone changes it", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, _} = Formats.create(scope, book, "pdf", %{})
    one = chapter(scope, book, "One", "Short.\n")

    {:ok, view, _} = live(conn, Paths.pages(book.uuid))
    typeset(view)
    assert has_element?(view, "#pages-count", "of 1 page")

    {:ok, stored} = Chapters.fetch_chapter(book, one.uuid)
    {:ok, _} = Chapters.save_chapter(scope, book, stored, long(700))
    Events.book_changed(book.uuid)

    typeset(view)
    refute has_element?(view, "#pages-count", "of 1 page")
  end

  test "a viewer sees the pages; someone who is not a member does not", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, _} = Formats.create(scope, book, "pdf", %{})
    chapter(scope, book, "One", "Text.\n")

    viewer = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: viewer.uuid, role: "viewer"})
    {:ok, view, _} = live(put_test_scope(conn, fake_scope(user: viewer)), Paths.pages(book.uuid))
    typeset(view)
    assert has_element?(view, "#page-1 svg")

    stranger = put_test_scope(conn, fake_scope(user: user_fixture()))
    assert {:error, {:live_redirect, %{to: to}}} = live(stranger, Paths.pages(book.uuid))
    assert to == Paths.index()
  end

  describe "page templates" do
    alias PhoenixKitBooks.Layout

    setup %{scope: scope, book: book} do
      {:ok, format} = Formats.create(scope, book, "pdf", %{})
      chapter(scope, book, "One", long(700))
      %{format: format}
    end

    test "the owner sees them beside the spread, a page of text first", %{conn: conn, book: book} do
      {:ok, view, _} = live(conn, Paths.pages(book.uuid))
      typeset(view)

      assert has_element?(view, "#layout-masters [role=tab][aria-selected=true]", "Text pages")
      assert has_element?(view, "#layout-body-header-verso-left option[selected][value=title]")
      assert has_element?(view, "#layout-body-header-recto-right option[selected][value=chapter]")
      assert has_element?(view, "#layout-body-footer-recto-center option[selected][value=page]")
      refute has_element?(view, "#layout-form input[type=text]")

      view |> element("#layout-masters [role=tab]", "Opening pages") |> render_click()
      assert has_element?(view, "#layout-opening-header-recto-right option[selected][value=none]")
    end

    test "a change is stored, logged and typeset", %{conn: conn, scope: scope, book: book} do
      {:ok, view, _} = live(conn, Paths.pages(book.uuid, page: 2))
      before = typeset(view)

      render_hook(view, "layout", %{
        "master" => "body",
        "layout" => %{
          "header" => %{"verso" => %{"left" => %{"kind" => "text", "text" => "Proof"}}}
        }
      })

      changed = typeset(view)
      assert has_element?(view, "#layout-body-header-verso-left-text[value=Proof]")
      assert has_element?(view, "#page-2")
      refute changed == before

      {:ok, stored} = Books.fetch_book(scope, book.uuid)

      assert Layout.read(stored)["masters"]["body"]["header"]["verso"]["left"] ==
               %{"kind" => "text", "text" => "Proof"}

      assert_activity_logged("book.layout_changed", resource_uuid: book.uuid)
    end

    test "what the form cannot send is refused and nothing is stored", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      {:ok, view, _} = live(conn, Paths.pages(book.uuid))
      typeset(view)

      html =
        render_hook(view, "layout", %{
          "master" => "body",
          "layout" => %{"footer" => %{"recto" => %{"center" => %{"kind" => "script"}}}}
        })

      assert html =~ "Check the page template"
      assert render_hook(view, "layout", %{"master" => "cover"}) =~ "Check the page template"
      assert render_hook(view, "master", %{"master" => "cover"}) =~ "layout-body-header"

      {:ok, stored} = Books.fetch_book(scope, book.uuid)
      assert Layout.read(stored) == Layout.defaults()
    end

    test "pages that do not face have one page to set", %{conn: conn, scope: scope, book: book} do
      {:ok, single} = Formats.create(scope, book, "pdf", %{"facing" => "false"})
      {:ok, view, _} = live(conn, Paths.pages(book.uuid, format: single.uuid))
      typeset(view)

      assert has_element?(view, "#layout-body-header-recto-right")
      refute has_element?(view, "#layout-body-header-verso-left")
    end

    test "an editor and a viewer see the pages without the templates", ctx do
      %{conn: conn, book: book} = ctx

      for role <- ["editor", "viewer"] do
        user = user_fixture()
        Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: role})

        {:ok, view, _} =
          live(put_test_scope(conn, fake_scope(user: user)), Paths.pages(book.uuid))

        typeset(view)

        assert has_element?(view, "#page-1")
        refute has_element?(view, "#pages-layout")

        assert render_hook(view, "layout", %{
                 "master" => "body",
                 "layout" => %{"footer" => %{"recto" => %{"center" => %{"kind" => "none"}}}}
               }) =~ "You do not have permission"
      end
    end
  end

  describe "text styles" do
    alias PhoenixKitBooks.Styles

    setup %{scope: scope, book: book} do
      {:ok, format} = Formats.create(scope, book, "pdf", %{})
      chapter(scope, book, "One", long(700))
      %{format: format}
    end

    defp open_styles(conn, book) do
      {:ok, view, _} = live(conn, Paths.pages(book.uuid))
      typeset(view)
      view |> element("#layout-panels [role=tab]", "Text styles") |> render_click()
      view
    end

    test "the owner opens them from the panel, as the book has them", %{conn: conn, book: book} do
      {:ok, view, _} = live(conn, Paths.pages(book.uuid))
      typeset(view)

      assert has_element?(view, "#layout-form")
      refute has_element?(view, "#styles-form")

      view |> element("#layout-panels [role=tab]", "Text styles") |> render_click()

      refute has_element?(view, "#layout-form")

      assert has_element?(
               view,
               "#styles-font optgroup[label=Serif] option[selected]",
               "Libertinus Serif"
             )

      assert has_element?(view, "#styles-font optgroup[label='Sans-serif'] option", "PT Sans")
      assert has_element?(view, "#styles-heading_font optgroup option", "EB Garamond")
      assert has_element?(view, "#styles-size option[selected]", "10.5 pt")
      assert has_element?(view, "#styles-heading_font option[selected]", "Same as the text")
      assert has_element?(view, "#styles-hyphenate[checked]")
      assert has_element?(view, "#styles-opening_page option[selected]", "The next page")
    end

    test "a change is stored, logged and typeset", %{conn: conn, scope: scope, book: book} do
      view = open_styles(conn, book)
      refute has_element?(view, "#pages-count", "of 1 page")
      count = view |> element("#pages-count") |> render()

      view
      |> form("#styles-form", %{
        "styles" => %{"size" => "12", "leading" => "loose", "hyphenate" => "false"}
      })
      |> render_change()

      typeset(view)
      assert has_element?(view, "#styles-size option[selected][value='12']")
      refute has_element?(view, "#styles-hyphenate[checked]")
      # Larger type on the same pages: more of them.
      refute view |> element("#pages-count") |> render() == count

      {:ok, stored} = Books.fetch_book(scope, book.uuid)
      styles = Styles.read(stored)
      assert {styles["size"], styles["leading"], styles["hyphenate"]} == {"12", "loose", false}
      assert styles["font"] == "Libertinus Serif"
      assert_activity_logged("book.styles_changed", resource_uuid: book.uuid)
    end

    test "what the form cannot send is refused and nothing is stored", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      view = open_styles(conn, book)

      assert render_hook(view, "styles", %{"styles" => %{"font" => "Comic Sans MS"}}) =~
               "Check the text styles."

      assert render_hook(view, "panel", %{"panel" => "covers"}) =~ "styles-form"

      {:ok, stored} = Books.fetch_book(scope, book.uuid)
      assert Styles.read(stored) == Styles.defaults()
    end

    test "an editor cannot change them", %{conn: conn, book: book} do
      user = user_fixture()
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "editor"})
      {:ok, view, _} = live(put_test_scope(conn, fake_scope(user: user)), Paths.pages(book.uuid))
      typeset(view)

      refute has_element?(view, "#layout-panels")

      assert render_hook(view, "styles", %{"styles" => %{"size" => "12"}}) =~
               "You do not have permission"
    end
  end

  describe "the PDF" do
    # The test app runs no Oban: core says it could not queue the PDF's thumbnail.
    @describetag :capture_log
    alias PhoenixKitBooks.Editions

    setup do
      root =
        Path.join(System.tmp_dir!(), "books-lv-editions-#{System.unique_integer([:positive])}")

      File.mkdir_p!(root)
      # Core's migration seeds a local bucket at priv/media of the working
      # directory, and a library's profile stores into it: it is pointed at the
      # test's own directory, so no file lands in this repository.
      Repo.update_all(PhoenixKit.Modules.Storage.Bucket, set: [endpoint: root])

      Repo.insert!(%PhoenixKit.Modules.Storage.Bucket{
        name: "Test",
        provider: "local",
        endpoint: root,
        enabled: true
      })

      # Core remembers the enabled buckets for a while.
      :persistent_term.erase(:phoenix_kit_buckets_cache)

      on_exit(fn ->
        :persistent_term.erase(:phoenix_kit_buckets_cache)
        File.rm_rf!(root)
      end)

      :ok
    end

    test "is generated from the page, and the newest is offered for download", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      {:ok, format} = Formats.create(scope, book, "pdf", %{})
      chapter(scope, book, "One", "Text.\n")

      {:ok, view, _} = live(conn, Paths.pages(book.uuid))
      typeset(view)
      refute has_element?(view, "#pages-download")

      view |> element("#pages-generate") |> render_click()
      assert typeset(view) =~ "The PDF was generated"

      assert [edition] = Editions.list(scope, book)
      assert has_element?(view, "#pages-download[download][href='#{edition.url}']")
      assert has_element?(view, "#pages-open[target=_blank][href='#{edition.open_url}']")
      assert_activity_logged("format.generated", resource_uuid: format.uuid)

      # Whoever opens the page later is offered it too; a viewer cannot generate.
      user = user_fixture()
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
      {:ok, view, _} = live(put_test_scope(conn, fake_scope(user: user)), Paths.pages(book.uuid))
      typeset(view)
      assert has_element?(view, "#pages-download")
      refute has_element?(view, "#pages-generate")
    end
  end

  test "a book that cannot be typeset says so and keeps the page up", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, _} = Formats.create(scope, book, "pdf", %{})

    defmodule Failing do
      @behaviour PhoenixKitBooks.Typesetter
      def svg(_source, _assets), do: {:error, {:typeset, "unknown variable: x"}}
      def pdf(_source, _assets), do: {:error, {:typeset, "unknown variable: x"}}
    end

    Application.put_env(:phoenix_kit_books, :typesetter, Failing)
    on_exit(fn -> Application.delete_env(:phoenix_kit_books, :typesetter) end)

    {:ok, view, _} = live(conn, Paths.pages(book.uuid))
    typeset(view)

    assert has_element?(view, "#pages-error", "The book could not be typeset.")
    refute has_element?(view, "#pages-typesetting")
    refute has_element?(view, "#pages-spread")
  end
end
