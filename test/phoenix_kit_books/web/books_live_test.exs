defmodule PhoenixKitBooks.Web.BooksLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKit.Modules.Storage.File
  alias PhoenixKitBooks.{Books, Covers, Galleries, Paths}
  alias PhoenixKitBooks.Test.Repo

  defp signed_in(conn, opts \\ []) do
    user = user_fixture()
    scope = fake_scope([user_uuid: user.uuid, email: user.email] ++ opts)
    {put_test_scope(conn, scope), scope}
  end

  describe "the page" do
    test "renders the empty state at the path Paths.index/0 produces", %{conn: conn} do
      {:ok, _view, html} = live(put_test_scope(conn, fake_scope()), Paths.index())

      assert html =~ "No books yet"
      assert html =~ "Books you create will be listed here."
    end

    test "is also served under a locale prefix, as a multilingual host mounts it", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/en/admin/books")
      assert html =~ "No books yet"
    end

    test "renders no in-body page header and no page-level width cap", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/admin/books")

      # The admin layout renders `page_title`; the page must not render a second
      # title or cap the page-level wrapper.
      refute html =~ "<h1"
      assert html =~ ~s|<div class="flex flex-col px-4 py-6 gap-6">|
    end
  end

  describe "the list" do
    test "shows the caller's books and nobody else's", %{conn: conn} do
      {conn, scope} = signed_in(conn)
      {_other_conn, other} = signed_in(conn)
      {:ok, _} = Books.create_book(scope, %{"title" => "Mine"})
      {:ok, _} = Books.create_book(other, %{"title" => "Theirs"})

      {:ok, _view, html} = live(conn, Paths.index())

      assert html =~ "Mine"
      refute html =~ "Theirs"
      refute html =~ "All books"
    end

    test "a book with cover artwork shows its front beside the title", %{conn: conn} do
      {conn, scope} = signed_in(conn)
      {:ok, plain} = Books.create_book(scope, %{"title" => "Plain"})
      {:ok, book} = Books.create_book(scope, %{"title" => "Covered"})
      {:ok, library} = Galleries.library(scope, book, create: true)

      file =
        Repo.insert!(%File{
          library_uuid: library.uuid,
          original_file_name: "wrap.png",
          file_name: "wrap.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: String.duplicate("a", 64),
          user_file_checksum: Ecto.UUID.generate(),
          size: 70,
          user_uuid: Books.user_uuid(scope),
          status: "active"
        })

      {:ok, book} = Covers.set_image(scope, book, "wrap", file.uuid)
      {:ok, _} = Covers.change(scope, book, %{"mode" => "one"})

      {:ok, view, _html} = live(conn, Paths.index())

      assert has_element?(view, "#cover-#{book.uuid}[data-side=right][src*='#{file.uuid}']")
      refute has_element?(view, "#cover-#{plain.uuid}")
    end

    test "a manager may switch to every book", %{conn: conn} do
      {_conn, other} = signed_in(conn)
      {:ok, _} = Books.create_book(other, %{"title" => "Theirs"})
      {conn, _admin} = signed_in(conn, permissions: ["books", "*"])

      {:ok, view, html} = live(conn, Paths.index())
      refute html =~ "Theirs"

      assert view |> element("button[phx-value-which=all]") |> render_click() =~ "Theirs"
    end

    test "the all-books switch is ignored for someone who is not a manager", %{conn: conn} do
      {_conn, other} = signed_in(conn)
      {:ok, _} = Books.create_book(other, %{"title" => "Theirs"})
      {conn, _scope} = signed_in(conn)

      {:ok, view, _html} = live(conn, Paths.index())

      refute render_click(view, "show", %{"which" => "all"}) =~ "Theirs"
    end
  end

  describe "New book" do
    test "leads to the form a book is made with", %{conn: conn} do
      {conn, _scope} = signed_in(conn)
      {:ok, view, _html} = live(conn, Paths.index())

      assert {:error, {:live_redirect, %{to: to}}} =
               view |> element("#new-book") |> render_click()

      assert to == Paths.new_book()
    end
  end

  describe "trash" do
    test "moves a book to the trash and restores it", %{conn: conn} do
      {conn, scope} = signed_in(conn)
      {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
      {:ok, view, _html} = live(conn, Paths.index())

      html = view |> element("#book-#{book.uuid} button[phx-click=trash_book]") |> render_click()
      assert html =~ "No books yet"
      assert_activity_logged("book.trashed", resource_uuid: book.uuid)

      assert view |> element("#toggle-trash") |> render_click() =~ "Presses"

      view |> element("#book-#{book.uuid} button[phx-click=restore_book]") |> render_click()
      assert [%{title: "Presses"}] = Books.list_books(scope)
      assert_activity_logged("book.restored", resource_uuid: book.uuid)
    end

    test "a hand-made event cannot trash someone else's book", %{conn: conn} do
      {_conn, other} = signed_in(conn)
      {:ok, book} = Books.create_book(other, %{"title" => "Theirs"})
      {conn, _scope} = signed_in(conn)
      {:ok, view, _html} = live(conn, Paths.index())

      render_click(view, "trash_book", %{"uuid" => book.uuid})

      assert [%{title: "Theirs"}] = Books.list_books(other)
      refute_activity_logged("book.trashed")
    end
  end
end
