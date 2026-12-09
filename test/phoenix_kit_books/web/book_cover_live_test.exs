defmodule PhoenixKitBooks.Web.BookCoverLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKitBooks.{Books, Chapters, Covers, Editions, Formats, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    user = user_fixture()
    scope = fake_scope(user: user)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    %{conn: put_test_scope(conn, scope), scope: scope, book: book}
  end

  defp stored(scope, book), do: scope |> Books.fetch_book(book.uuid) |> elem(1) |> Covers.read()

  test "the tab opens the page, which asks for a PDF format first", %{conn: conn, book: book} do
    {:ok, view, _} = live(conn, Paths.book(book.uuid))

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#book-tabs a", "Cover") |> render_click()

    assert to == Paths.cover(book.uuid)
    {:ok, view, html} = live(conn, to)
    assert has_element?(view, "#book-tabs a.tab-active", "Cover")
    assert html =~ "The cover&#39;s size comes from a PDF format"
    refute has_element?(view, "#cover-image")
    # The artwork is chosen all the same.
    assert has_element?(view, "#cover-slot-front button", "Choose an image")
  end

  describe "with a format" do
    setup %{scope: scope, book: book} do
      {:ok, format} = Formats.create(scope, book, "pdf", %{"name" => "Paperback"})
      {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => "One"})
      {:ok, _} = Chapters.save_chapter(scope, book, chapter, "Text.\n")
      %{format: format}
    end

    test "the cover is drawn for the format, with its size and guides", ctx do
      %{conn: conn, book: book} = ctx
      {:ok, view, _} = live(conn, Paths.cover(book.uuid))
      html = render_async(view, 10_000)

      assert has_element?(view, "#cover-image svg")

      assert has_element?(
               view,
               "#cover-format-select option[selected]",
               "Paperback (148 × 210 mm)"
             )

      # Two A5 pages, a spine of two pages' paper and the bleed around.
      assert html =~ "Whole cover: 302.464 × 216.35 mm (3572 × 2555 px)"
      assert html =~ "Front and back, each: 151.175 × 216.35 mm (1786 × 2555 px)"
      assert html =~ "Spine: 0.114 mm for 2 pages"
      assert html =~ "A spine has text from 79 pages; this book is thinner."
      # The format names no printer: what is usual is said instead.
      assert has_element?(
               view,
               "#cover-too-thin",
               "A paperback is bound from about 24 pages; the spine shown is for 1 page."
             )
    end

    test "a book thinner than the format's printer binds is said to be", ctx do
      %{conn: conn, scope: scope, book: book, format: format} = ctx
      {:ok, _} = Formats.update(scope, book, format.uuid, %{"printer" => "kdp"})
      {:ok, view, _} = live(conn, Paths.cover(book.uuid))
      render_async(view, 10_000)

      assert has_element?(
               view,
               "#cover-too-thin",
               "binds a book from 24 pages; the spine shown is for 1 page."
             )
    end

    test "the artwork's way and the spine are changed and kept", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      {:ok, view, _} = live(conn, Paths.cover(book.uuid))
      render_async(view, 10_000)

      assert has_element?(view, "#cover-slot-front")
      assert has_element?(view, "#cover-slot-back")
      refute has_element?(view, "#cover-slot-wrap")

      view
      |> form("#cover-form", cover: %{color: "#22333b", ink: "light", spine_text: "false"})
      |> render_change()

      assert %{"color" => "#22333b", "ink" => "light", "spine_text" => false} =
               stored(scope, book)

      assert_activity_logged("cover.changed", resource_uuid: book.uuid)

      view |> form("#cover-form", cover: %{mode: "one"}) |> render_change()
      render_async(view, 10_000)
      assert stored(scope, book)["mode"] == "one"
      assert has_element?(view, "#cover-slot-wrap button", "Choose an image")
      refute has_element?(view, "#cover-slot-front")
      refute has_element?(view, "#cover-color")
      assert has_element?(view, "#cover-image svg")

      # A value that does not hold changes nothing.
      render_change(view, "change", %{"cover" => %{"mode" => "three"}})
      assert stored(scope, book)["mode"] == "one"
    end

    test "choosing an image opens the book's media for that place", ctx do
      %{conn: conn, book: book} = ctx
      {:ok, view, _} = live(conn, Paths.cover(book.uuid))

      refute has_element?(view, "#cover-picker-modal")
      view |> element("#cover-slot-back button", "Choose an image") |> render_click()
      assert has_element?(view, "#cover-picker-modal", "Back cover")

      # A file that is not the book's is refused.
      send(
        view.pid,
        {PhoenixKitWeb.Components.MediaBrowser, "cover-picker", {:picked, [Ecto.UUID.generate()]}}
      )

      assert render(view) =~ "Check the cover&#39;s settings."
      refute has_element?(view, "#cover-picker-modal")
    end

    test "a viewer sees the cover and changes nothing", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      user = user_fixture()
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
      {:ok, view, _} = live(put_test_scope(conn, fake_scope(user: user)), Paths.cover(book.uuid))
      render_async(view, 10_000)

      assert has_element?(view, "#cover-image svg")
      refute has_element?(view, "#cover-form")
      refute has_element?(view, "#cover-template")
      refute has_element?(view, "#cover-slot-front button")

      render_change(view, "change", %{"cover" => %{"mode" => "one"}})
      render_click(view, "clear", %{"slot" => "front"})
      render_click(view, "pick", %{"slot" => "front"})
      render_click(view, "template", %{})
      assert stored(scope, book)["mode"] == "two"
      refute has_element?(view, "#cover-picker-modal")
    end

    @tag :capture_log
    test "a template is made for the format and kept in the book's media", ctx do
      %{conn: conn, scope: scope, book: book, format: format} = ctx

      root = Path.join(System.tmp_dir!(), "books-lv-cover-#{System.unique_integer([:positive])}")
      File.mkdir_p!(root)
      Repo.update_all(PhoenixKit.Modules.Storage.Bucket, set: [endpoint: root])

      Repo.insert!(%PhoenixKit.Modules.Storage.Bucket{
        name: "Test",
        provider: "local",
        endpoint: root,
        enabled: true
      })

      :persistent_term.erase(:phoenix_kit_buckets_cache)

      on_exit(fn ->
        :persistent_term.erase(:phoenix_kit_buckets_cache)
        File.rm_rf!(root)
      end)

      {:ok, view, _} = live(conn, Paths.cover(book.uuid))
      render_async(view, 10_000)
      view |> element("#cover-template") |> render_click()
      assert render_async(view, 10_000) =~ "The template was generated and kept"
      assert [%{part: "template", format_uuid: uuid}] = Editions.list(scope, book)
      assert uuid == format.uuid

      # The Formats tab lists it with the format, and says a cover needs artwork.
      {:ok, view, _} = live(conn, Paths.formats(book.uuid))
      assert has_element?(view, "#editions-#{format.uuid}", "Cover template")
      view |> element("#cover-#{format.uuid}") |> render_click()
      assert render_async(view, 10_000) =~ "The cover has no artwork yet."
    end
  end
end
