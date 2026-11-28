defmodule PhoenixKitBooks.Web.BooksLive do
  @moduledoc """
  The books list — the module's landing page at `/admin/books`.

  Routed by the `live_view:` field of the `:admin_books` tab in
  `PhoenixKitBooks.admin_tabs/0`; core generates the route inside its admin
  `live_session` and applies the admin layout.

  The module stores no books yet, so the page renders its empty state only.
  """

  use PhoenixKitWeb, :live_view
  # After `use PhoenixKitWeb`, so the gettext macros call this module's backend.
  use Gettext, backend: PhoenixKitBooks.Gettext

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, page_title: gettext("Books"), books: [])}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col px-4 py-6 gap-6">
      <.empty_state
        :if={@books == []}
        icon="hero-book-open"
        title={gettext("No books yet")}
        description={gettext("Books you create will be listed here.")}
      />
    </div>
    """
  end
end
