defmodule PhoenixKitBooks.Web.BooksLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKitBooks.Paths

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
