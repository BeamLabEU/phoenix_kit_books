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
      format: %{name: "Paperback", width: "130", height: "200", bleed_top: "3"}
    )
    |> render_submit()

    refute has_element?(view, "#format-form")
    assert [format] = Formats.list(book)
    settings = Formats.settings(format)
    assert Formats.page_size(settings) == {130_000, 200_000}
    assert settings["bleed_top"] == 3_000
    refute settings["margins"] or settings["facing"]

    assert has_element?(view, "#format-#{format.uuid}", "Paperback")
    assert has_element?(view, "#format-#{format.uuid}", "130 × 200 mm")
    assert has_element?(view, "#format-#{format.uuid}", "No margins")
    assert_activity_logged("format.created", resource_uuid: format.uuid)
  end

  test "a refused value stays in the form, marked", %{conn: conn, book: book} do
    {:ok, view, _} = live(conn, Paths.formats(book.uuid))
    view |> element("#add-format button[phx-value-kind=pdf]") |> render_click()

    html = view |> form("#format-form", format: %{margin_top: "tall"}) |> render_submit()
    assert html =~ "Check this value."
    assert has_element?(view, "#format-margin-top[value=tall]")
    assert Formats.list(book) == []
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
    refute has_element?(view, "#format-#{format.uuid} button")
    assert has_element?(view, "#book-units-select[disabled]")

    render_click(view, "add", %{"kind" => "epub"})
    render_click(view, "delete", %{"id" => format.uuid})
    render_change(view, "units", %{"units" => "us"})
    assert [_] = Formats.list(book)
    {:ok, stored} = Books.fetch_book(scope, book.uuid)
    assert Formats.units(stored) == "metric"
  end
end
