defmodule PhoenixKitBooks.Web.BookLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKitBooks.{Books, Chapters, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    %{conn: put_test_scope(conn, scope), scope: scope, book: book}
  end

  defp titles(book), do: book |> Chapters.list_chapters() |> Enum.map(& &1.title)

  defp chapter(scope, book, title) do
    {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => title})
    chapter
  end

  defp stranger(conn) do
    user = user_fixture()
    put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))
  end

  defp viewer(conn, book) do
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
    put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))
  end

  describe "opening a book" do
    test "shows the chapters in order", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")
      chapter(scope, book, "Two")

      {:ok, _view, html} = live(conn, Paths.book(book.uuid))

      assert html =~ "2 chapters"
      assert html =~ ~r/One.*Two/s
      refute html =~ "<h1"
    end

    test "a book without chapters says so", %{conn: conn, book: book} do
      {:ok, _view, html} = live(conn, Paths.book(book.uuid))
      assert html =~ "No chapters yet"
    end

    test "someone who is not a member is sent back to the list", %{conn: conn, book: book} do
      assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
               live(stranger(conn), Paths.book(book.uuid))

      assert to == Paths.index()
      assert flash["error"] =~ "does not exist"
    end

    test "so is anyone asking for a book that is not there", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: _}}} = live(conn, Paths.book("nope"))
    end

    test "a viewer reads the list and gets no controls", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")

      {:ok, view, html} = live(viewer(conn, book), Paths.book(book.uuid))

      assert html =~ "One"
      refute has_element?(view, "#new-chapter-form")
      refute has_element?(view, "#book-properties")
      refute has_element?(view, "button[phx-click=trash_chapter]")
    end
  end

  describe "the book's summary" do
    test "shows the subtitle and the authors, and leads an owner to the properties", ctx do
      %{conn: conn, scope: scope, book: book} = ctx

      {:ok, _} =
        Books.update_book(scope, book, %{
          "subtitle" => "How printing began",
          "contributors" => [
            %{"role" => "author", "name" => "Anna Kask"},
            %{"role" => "editor", "name" => "Not An Author"},
            %{"role" => "author", "name" => "Jaan Tamm"}
          ]
        })

      {:ok, view, html} = live(conn, Paths.book(book.uuid))

      assert html =~ "How printing began"
      assert html =~ "Anna Kask, Jaan Tamm"
      refute html =~ "Not An Author"
      assert has_element?(view, ~s|a#book-properties[href="#{Paths.properties(book.uuid)}"]|)
    end
  end

  describe "chapters" do
    test "adds a chapter at the end", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      html = view |> form("#new-chapter-form", chapter: %{title: "Two"}) |> render_submit()

      assert html =~ "Two"
      assert titles(book) == ["One", "Two"]
      assert_activity_logged("chapter.created")
    end

    test "a chapter needs a title", %{conn: conn, book: book} do
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> form("#new-chapter-form", chapter: %{title: " "}) |> render_submit()

      assert titles(book) == []
    end

    test "renames a chapter", %{conn: conn, scope: scope, book: book} do
      one = chapter(scope, book, "One")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> element("#chapter-#{one.uuid} button[phx-click=rename_chapter]") |> render_click()

      view
      |> form("#rename-chapter-#{one.uuid}", chapter: %{title: "Mainz"})
      |> render_submit()

      assert titles(book) == ["Mainz"]
      assert_activity_logged("chapter.renamed", resource_uuid: one.uuid)
    end

    test "moves a chapter up and down", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")
      two = chapter(scope, book, "Two")
      chapter(scope, book, "Three")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> element("#chapter-#{two.uuid} button[phx-value-to=up]") |> render_click()
      assert titles(book) == ["Two", "One", "Three"]

      view |> element("#chapter-#{two.uuid} button[phx-value-to=down]") |> render_click()
      view |> element("#chapter-#{two.uuid} button[phx-value-to=down]") |> render_click()
      assert titles(book) == ["One", "Three", "Two"]
    end

    test "trashes a chapter and restores it", %{conn: conn, scope: scope, book: book} do
      one = chapter(scope, book, "One")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> element("#chapter-#{one.uuid} button[phx-click=trash_chapter]") |> render_click()
      assert titles(book) == []
      assert has_element?(view, "#trashed-chapter-#{one.uuid}")
      assert_activity_logged("chapter.trashed", resource_uuid: one.uuid)

      view
      |> element("#trashed-chapter-#{one.uuid} button[phx-click=restore_chapter]")
      |> render_click()

      assert titles(book) == ["One"]
    end
  end

  describe "events made by hand" do
    test "a viewer cannot add, move or trash a chapter", %{conn: conn, scope: scope, book: book} do
      one = chapter(scope, book, "One")
      chapter(scope, book, "Two")
      {:ok, view, _html} = live(viewer(conn, book), Paths.book(book.uuid))

      render_submit(view, "add_chapter", %{"chapter" => %{"title" => "Three"}})
      render_click(view, "move_chapter", %{"uuid" => one.uuid, "to" => "down"})
      render_click(view, "trash_chapter", %{"uuid" => one.uuid})

      assert titles(book) == ["One", "Two"]
    end

    test "a chapter of another book is not touched", %{conn: conn, scope: scope, book: book} do
      {:ok, elsewhere} = Books.create_book(scope, %{"title" => "Elsewhere"})
      theirs = chapter(scope, elsewhere, "Theirs")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      render_click(view, "trash_chapter", %{"uuid" => theirs.uuid})

      assert titles(elsewhere) == ["Theirs"]
    end

    test "losing access sends the caller back to the list", %{conn: conn, book: book} do
      conn = viewer(conn, book)
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      Repo.delete_all(Member)

      render_click(view, "move_chapter", %{"uuid" => Ecto.UUID.generate(), "to" => "up"})
      assert_redirect(view, Paths.index())
    end
  end
end
