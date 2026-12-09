defmodule PhoenixKitBooks.Web.BookFormatsLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKitBooks.{Books, Formats, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    %{conn: put_test_scope(conn, scope), scope: scope, book: book}
  end

  test "the tab opens the page, which starts empty", %{conn: conn, book: book} do
    {:ok, view, _} = live(conn, Paths.book(book.uuid))

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#book-tabs a", "Formats") |> render_click()

    assert to == Paths.formats(book.uuid)
    {:ok, view, html} = live(conn, to)
    assert has_element?(view, "#book-tabs a.tab-active", "Formats")
    assert html =~ "This book has no formats yet"
  end

  test "the owner adds a PDF with a custom page, margins and bleed", ctx do
    %{conn: conn, book: book} = ctx
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))

    view |> element("#add-format button[phx-value-kind=pdf]") |> render_click()
    assert has_element?(view, "#format-margin-inside")
    assert has_element?(view, "label", "Inner (mm)")
    refute has_element?(view, "#format-width")

    # Custom starts from the page that was chosen; single pages have left and right.
    view |> form("#format-form", format: %{size: "custom", facing: "false"}) |> render_change()
    assert has_element?(view, "#format-width[value='148']")
    assert has_element?(view, "label", "Left (mm)")

    view |> form("#format-form", format: %{margins: "false"}) |> render_change()
    refute has_element?(view, "#format-margin-inside")
    assert has_element?(view, "#format-bleed-top")

    view
    |> form("#format-form",
      format: %{name: "Paperback", width: "130", height: "200", bleed_top: "3", print: "true"}
    )
    |> render_submit()

    refute has_element?(view, "#format-form")
    assert [format] = Formats.list(book)
    settings = Formats.settings(format)
    assert Formats.page_size(settings) == {130_000, 200_000}
    assert settings["bleed_top"] == 3_000
    assert settings["print"]
    refute settings["margins"] or settings["facing"]

    assert has_element?(view, "#format-#{format.uuid}", "Paperback")
    assert has_element?(view, "#format-#{format.uuid}", "130 × 200 mm")
    assert has_element?(view, "#format-#{format.uuid}", "No margins")
    assert has_element?(view, "#format-#{format.uuid}", "For a printer")
    assert_activity_logged("format.created", resource_uuid: format.uuid)
  end

  test "a PDF checked for a printer shows what the printer would refuse", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, plain} = Formats.create(scope, book, "pdf", %{})
    {:ok, format} = Formats.create(scope, book, "pdf", %{"printer" => "kdp", "paper" => "cream"})
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))

    refute has_element?(view, "#check-#{plain.uuid}")
    assert has_element?(view, "#format-#{format.uuid}", "Amazon KDP paperback: Black ink, cream")

    view |> element("#check-#{format.uuid}") |> render_click()
    html = render_async(view)

    assert has_element?(view, "#report-#{format.uuid} li[data-check=pages_few][data-level=error]")
    assert has_element?(view, "#report-#{format.uuid} li[data-check=not_print]")
    assert html =~ "this paper takes 24 at least"

    # The form offers the paper once a printer is chosen; saving drops the report.
    view |> element("#format-#{plain.uuid} button[phx-click=edit]") |> render_click()
    refute has_element?(view, "#format-paper")
    view |> form("#format-form", format: %{printer: "kdp"}) |> render_change()
    assert has_element?(view, "#format-paper")
    render_click(view, "close")

    view |> element("#format-#{format.uuid} button[phx-click=edit]") |> render_click()
    view |> form("#format-form", format: %{print: "true"}) |> render_submit()
    refute has_element?(view, "#report-#{format.uuid}")
  end

  test "a refused value stays in the form, marked", %{conn: conn, book: book} do
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    view |> element("#add-format button[phx-value-kind=pdf]") |> render_click()

    html = view |> form("#format-form", format: %{margin_top: "tall"}) |> render_submit()
    assert html =~ "Check this value."
    assert has_element?(view, "#format-margin-top[value=tall]")
    assert Formats.list(book) == []
  end

  test "custom starts from the page on screen, and turning it swaps the sides", ctx do
    %{conn: conn, scope: scope, book: book} = ctx

    {:ok, format} =
      Formats.create(scope, book, "pdf", %{"size" => "letter", "orientation" => "landscape"})

    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    view |> element("#format-#{format.uuid} button[phx-click=edit]") |> render_click()

    view |> form("#format-form", format: %{size: "custom"}) |> render_change()
    assert has_element?(view, "#format-width[value='279.4']")
    assert has_element?(view, "#format-height[value='215.9']")

    view |> form("#format-form", format: %{orientation: "portrait"}) |> render_change()
    assert has_element?(view, "#format-width[value='215.9']")
    assert has_element?(view, "#format-height[value='279.4']")
  end

  test "a custom page summary derives orientation from its dimensions", ctx do
    %{conn: conn, scope: scope, book: book} = ctx

    {:ok, wide} =
      Formats.create(scope, book, "pdf", %{
        "size" => "custom",
        "orientation" => "portrait",
        "width" => "200",
        "height" => "130"
      })

    {:ok, square} =
      Formats.create(scope, book, "pdf", %{
        "size" => "custom",
        "orientation" => "portrait",
        "width" => "200",
        "height" => "200"
      })

    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    assert has_element?(view, "#format-#{wide.uuid}", "200 × 130 mm · Landscape")
    refute has_element?(view, "#format-#{wide.uuid}", "Portrait")

    assert has_element?(view, "#format-#{square.uuid}", "200 × 200 mm")
    refute has_element?(view, "#format-#{square.uuid}", "Portrait")
    refute has_element?(view, "#format-#{square.uuid}", "Landscape")
  end

  test "a unit change from another session closes the open form", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, format} = Formats.create(scope, book, "pdf", %{})
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    view |> element("#format-#{format.uuid} button[phx-click=edit]") |> render_click()
    assert has_element?(view, "#format-form")

    assert {:ok, _} = Formats.set_units(scope, book, "us")
    send(view.pid, {:books_book_changed, %{origin: nil}})

    refute has_element?(view, "#format-form")
    assert render(view) =~ "The unit system changed, so this form was closed."
  end

  test "deleting an edited format in another session closes the open form", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, format} = Formats.create(scope, book, "pdf", %{})
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    view |> element("#format-#{format.uuid} button[phx-click=edit]") |> render_click()
    assert has_element?(view, "#format-form")

    assert {:ok, _} = Formats.delete(scope, book, format.uuid)
    send(view.pid, {:books_book_changed, %{origin: nil}})

    refute has_element?(view, "#format-form")
  end

  test "changing the units shows the same lengths in inches", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, format} = Formats.create(scope, book, "pdf", %{"size" => "letter"})
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    assert has_element?(view, "#format-#{format.uuid}", "215.9 × 279.4 mm")

    view |> form("#book-units", units: "us") |> render_change()
    assert has_element?(view, "#format-#{format.uuid}", "8.5 × 11 in")

    view |> element("#format-#{format.uuid} button[phx-click=edit]") |> render_click()
    assert has_element?(view, "label", "Top (in)")
    view |> form("#format-form", format: %{}) |> render_submit()

    {:ok, same} = Formats.fetch(book, format.uuid)
    assert Formats.settings(same) == Formats.settings(format)
  end

  test "EPUB and the web edition are added once, edited and removed", ctx do
    %{conn: conn, book: book} = ctx
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))

    view |> element("#add-format button[phx-value-kind=epub]") |> render_click()
    view |> form("#format-form", format: %{toc_depth: "1", hyphenate: "false"}) |> render_submit()
    assert has_element?(view, "#add-format button[phx-value-kind=epub][disabled]")

    assert [epub] = Formats.list(book)
    assert %{"toc_depth" => "1", "hyphenate" => false} = Formats.settings(epub)
    assert has_element?(view, "#format-#{epub.uuid}", "Chapters only")

    view |> element("#add-format button[phx-value-kind=web]") |> render_click()
    view |> form("#format-form", format: %{theme: "dark"}) |> render_submit()
    assert length(Formats.list(book)) == 2

    view |> element("#format-#{epub.uuid} button[phx-click=delete]") |> render_click()
    refute has_element?(view, "#format-#{epub.uuid}")
    assert [%{kind: "web"}] = Formats.list(book)
  end

  test "an editor sees the formats and cannot change them", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    {:ok, format} = Formats.create(scope, book, "pdf", %{})
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "editor"})
    conn = put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))

    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    assert has_element?(view, "#format-#{format.uuid}", "A5")
    refute has_element?(view, "#add-format")
    # Generating adds a file to the library, which an editor may do.
    assert has_element?(view, "#format-#{format.uuid} button#generate-#{format.uuid}")
    refute has_element?(view, "#format-#{format.uuid} button[phx-click=edit]")
    refute has_element?(view, "#format-#{format.uuid} button[phx-click=delete]")
    assert has_element?(view, "#book-units-select[disabled]")

    render_click(view, "add", %{"kind" => "epub"})
    render_click(view, "delete", %{"id" => format.uuid})
    render_change(view, "units", %{"units" => "us"})
    assert [_] = Formats.list(book)
    {:ok, stored} = Books.fetch_book(scope, book.uuid)
    assert Formats.units(stored) == "metric"
  end

  describe "generated files" do
    # The test app runs no Oban: core says it could not queue the PDF's thumbnail.
    @describetag :capture_log
    alias PhoenixKitBooks.{Chapters, Editions}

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

    setup %{scope: scope, book: book} do
      {:ok, format} = Formats.create(scope, book, "pdf", %{})
      {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => "One"})
      {:ok, _} = Chapters.save_chapter(scope, book, chapter, "Text.\n")
      %{format: format}
    end

    test "a PDF format is generated, kept and offered for download", ctx do
      %{conn: conn, scope: scope, book: book, format: format} = ctx
      {:ok, epub} = Formats.create(scope, book, "epub", %{})
      {:ok, view, _} = live(conn, Paths.formats(book.uuid))

      refute has_element?(view, "#editions-#{format.uuid}")
      refute has_element?(view, "#generate-#{epub.uuid}")

      view |> element("#generate-#{format.uuid}") |> render_click()
      html = render_async(view, 10_000)
      assert html =~ "The PDF was generated and kept in the book&#39;s media."

      assert [edition] = Editions.list(scope, book)
      row = "#edition-#{edition.file_uuid}"
      assert has_element?(view, row, "Presses - PDF A5")
      assert has_element?(view, row, "1 page")
      assert has_element?(view, "#{row} a[download][href='#{edition.url}']", "Download")
      assert has_element?(view, "#{row} a[target=_blank][href='#{edition.open_url}']", "Open")
      assert_activity_logged("format.generated", resource_uuid: format.uuid)

      # A second one is listed above the first.
      view |> element("#generate-#{format.uuid}") |> render_click()
      render_async(view, 10_000)

      assert view
             |> element("#editions-#{format.uuid}")
             |> render()
             |> String.split("<li")
             |> length() == 3
    end

    test "a file generated for a printer is checked, and its errors are said", ctx do
      %{conn: conn, scope: scope, book: book, format: plain} = ctx
      {:ok, format} = Formats.create(scope, book, "pdf", %{"name" => "KDP", "printer" => "kdp"})
      {:ok, view, _} = live(conn, Paths.formats(book.uuid))

      view |> element("#generate-#{plain.uuid}") |> render_click()
      html = render_async(view, 10_000)
      refute html =~ "its printer would refuse it"
      refute has_element?(view, "#report-#{plain.uuid}")

      # One page: fewer than the printer binds.
      view |> element("#generate-#{format.uuid}") |> render_click()
      render_async(view, 10_000)
      html = render_async(view, 10_000)

      assert html =~ "The file was generated, but its printer would refuse it"
      assert has_element?(view, "#report-#{format.uuid} li[data-check=pages_few]")
      assert [_, _] = Editions.list(scope, book)
    end

    test "a viewer downloads what was generated and cannot generate", ctx do
      %{conn: conn, scope: scope, book: book, format: format} = ctx
      {:ok, edition} = Editions.generate(scope, book, format)

      user = user_fixture()
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})

      {:ok, view, _} =
        live(put_test_scope(conn, fake_scope(user: user)), Paths.formats(book.uuid))

      assert has_element?(view, "#edition-#{edition.file_uuid} a[download]")
      refute has_element?(view, "#generate-#{format.uuid}")

      assert render_hook(view, "generate", %{"id" => format.uuid}) |> is_binary()
      assert render_async(view, 10_000) =~ "You do not have permission"
      assert [_] = Editions.list(scope, book)
    end
  end
end
