defmodule PhoenixKitBooks.Web.BookMediaLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKit.Modules.Storage.{File, Libraries}
  alias PhoenixKitBooks.{Books, Galleries, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    scope = fake_scope(user: user_fixture())
    {:ok, book} = Books.create_book(scope, %{title: "Photo book"})
    %{scope: scope, book: book, conn: put_test_scope(conn, scope)}
  end

  defp file(book, scope, name) do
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

  defp viewer_conn(conn, book) do
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
    put_test_scope(conn, fake_scope(user: user))
  end

  test "the book page's tabs lead to its media", %{conn: conn, book: book} do
    {:ok, view, _} = live(conn, Paths.book(book.uuid))
    assert has_element?(view, "#book-tabs a.tab-active[href='#{Paths.book(book.uuid)}']")

    assert {:error, {:live_redirect, %{to: to}}} =
             view |> element("#book-tabs a", "Media") |> render_click()

    assert to == Paths.media(book.uuid)
  end

  test "a writer browses the book's own library, and no other book's", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    mine = file(book, scope, "Beach.png")
    {:ok, elsewhere} = Books.create_book(scope, %{title: "Another"})
    foreign = file(elsewhere, scope, "Harbour.png")

    {:ok, view, _} = live(conn, Paths.media(book.uuid))
    assert has_element?(view, "#book-tabs a.tab-active", "Media")
    assert has_element?(view, "#book-header #book-summary", "0 chapters")
    assert has_element?(view, ~s|a#book-properties[href="#{Paths.properties(book.uuid)}"]|)
    assert has_element?(view, "#book-media [phx-value-file-uuid='#{mine.uuid}']")
    refute render(view) =~ foreign.uuid
  end

  test "opening the page makes the private library for a writer only", ctx do
    %{conn: conn, book: book} = ctx
    slug = "books-" <> book.uuid

    {:ok, view, _} = live(viewer_conn(conn, book), Paths.media(book.uuid))
    assert Libraries.get_hidden_library_by_slug(slug) == nil
    refute has_element?(view, "#book-media")
    assert render(view) =~ "This book has no media yet"

    {:ok, view, _} = live(conn, Paths.media(book.uuid))
    assert %{visibility: "private", kind: "system"} = Libraries.get_hidden_library_by_slug(slug)
    assert has_element?(view, "#book-media")
  end

  test "a viewer sees the files and no way to upload", ctx do
    %{conn: conn, scope: scope, book: book} = ctx
    file = file(book, scope, "Beach.png")

    {:ok, writer, _} = live(conn, Paths.media(book.uuid))
    assert has_element?(writer, "input[type=file]")

    {:ok, view, _} = live(viewer_conn(conn, book), Paths.media(book.uuid))
    assert has_element?(view, "#book-media [phx-value-file-uuid='#{file.uuid}']")
    refute has_element?(view, "input[type=file]")
  end

  test "a book the caller may not open sends them to the list", %{conn: conn, book: book} do
    conn = put_test_scope(conn, fake_scope(user: user_fixture()))
    assert {:error, {:live_redirect, %{to: to}}} = live(conn, Paths.media(book.uuid))
    assert to == Paths.index()
  end
end
