defmodule PhoenixKitBooks.Web.BookTabs do
  @moduledoc "The tabs a book's pages share: its outline and its media."
  use Phoenix.Component
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKitBooks.Paths

  attr(:book, :map, required: true)
  attr(:active, :atom, required: true, values: [:outline, :media])

  def book_tabs(assigns) do
    ~H"""
    <nav id="book-tabs" role="tablist" class="tabs tabs-border">
      <.link
        :for={
          {key, label, path} <- [
            {:outline, gettext("Book outline"), Paths.book(@book.uuid)},
            {:media, gettext("Media"), Paths.media(@book.uuid)}
          ]
        }
        navigate={path}
        role="tab"
        aria-selected={to_string(key == @active)}
        class={["tab", key == @active && "tab-active"]}
      >
        {label}
      </.link>
    </nav>
    """
  end
end
