defmodule PhoenixKitBooks.Web.BookMediaLive do
  @moduledoc """
  A book's media (`/admin/books/:uuid/media`): core's media browser over the
  book's own private Storage library.

  The library is made the first time a member who may write opens this page
  or a gallery's picker. A viewer browses it read-only. The browser's events
  go to the component, not through this page, so the role is read again
  whenever the book changes and decides `readonly` on the next render.
  """

  use PhoenixKitWeb, :live_view
  use PhoenixKitWeb.Components.MediaBrowser.Embed, url_sync: [id: "book-media"]
  use Gettext, backend: PhoenixKitBooks.Gettext

  import PhoenixKitBooks.Web.BookHeader

  alias PhoenixKitBooks.{Books, Chapters, Errors, Events, Galleries, Paths}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.BookForm
  alias PhoenixKitWeb.Components.MediaBrowser

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Media"),
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       book: nil,
       chapters: [],
       library: nil,
       error: nil,
       subscribed: nil
     )}
  end

  @impl true
  def handle_params(%{"uuid" => uuid}, _uri, socket) do
    if socket.assigns.book && socket.assigns.book.uuid == uuid,
      do: {:noreply, socket},
      else: {:noreply, load(socket, uuid)}
  end

  @impl true
  def handle_info({event, payload}, socket)
      when event in [:books_chapter_saved, :books_book_changed] do
    if Events.own?(payload) or is_nil(socket.assigns.book),
      do: {:noreply, socket},
      else: {:noreply, load(socket, socket.assigns.book.uuid)}
  end

  defp load(socket, uuid) do
    scope = socket.assigns[:phoenix_kit_current_scope]

    with {:ok, book} <- Books.fetch_book(scope, uuid),
         can_write = Books.can?(book.role, :write),
         {:ok, library, error} <- library(scope, book, can_write) do
      subscribed =
        if connected?(socket) and socket.assigns.subscribed != book.uuid do
          Events.subscribe(book.uuid)
          book.uuid
        else
          socket.assigns.subscribed
        end

      assign(socket,
        book: book,
        chapters: Chapters.list_chapters(book),
        library: library,
        error: error,
        can_write: can_write,
        subscribed: subscribed,
        page_title: gettext("Media"),
        page_crumbs: [
          %{label: Book.title_in(book, BookForm.viewing_language()), path: Paths.book(book.uuid)}
        ]
      )
    else
      _ ->
        socket
        |> put_flash(:error, Errors.message(:not_found))
        |> push_navigate(to: Paths.index())
    end
  end

  defp library(scope, book, can_write) do
    case Galleries.library(scope, book, create: can_write) do
      {:ok, library} -> {:ok, library, nil}
      {:error, :not_found} -> :error
      {:error, reason} -> {:ok, nil, Errors.message(reason)}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@book} class="flex flex-col px-4 py-6 gap-6">
      <.book_header book={@book} chapters={@chapters} active={:media} />
      <p :if={@error} role="alert" class="alert alert-error">{@error}</p>
      <.empty_state
        :if={!@library && !@error}
        icon="hero-photo"
        title={gettext("This book has no media yet")}
        description={gettext("Images and files added to the book will appear here.")}
      />
      <.live_component
        :if={@library}
        module={MediaBrowser}
        id="book-media"
        library_uuid={@library.uuid}
        readonly={!@can_write}
        removal_guard={PhoenixKitBooks.Galleries.RemovalGuard}
        phoenix_kit_current_user={assigns[:phoenix_kit_current_user]}
        phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
        on_navigate={:navigate}
        initial_params={@initial_params}
        parent_uploads={@uploads}
      />
    </div>
    """
  end
end
