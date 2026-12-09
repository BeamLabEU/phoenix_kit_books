defmodule PhoenixKitBooks.Web.BooksLive do
  @moduledoc """
  The books list — the module's landing page at `/admin/books`.

  Routed by the `live_view:` field of the `:admin_books` tab in
  `PhoenixKitBooks.admin_tabs/0`; core generates the route inside its admin
  `live_session` and applies the admin layout.

  A person sees the books they are a member of. A manager (`books.manage`)
  may switch to every book. Trashed books are a second view of the same list,
  from which a book is restored.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKitBooks.{Books, Covers, Errors, Paths}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.{Activity, BookForm}

  # No queries here: `mount/3` runs twice (the dead render and the socket).
  # The list is loaded once per navigation in `handle_params/3`.
  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Books"),
       books: [],
       covers: %{},
       viewing: BookForm.viewing_language(),
       show: :mine,
       trashed: false,
       manager?: false
     )}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, socket |> assign(:manager?, Books.manager?(scope(socket))) |> load_books()}
  end

  @impl true
  def handle_event("show", %{"which" => which}, socket) do
    # Only a manager is ever shown every book; `list_books/2` checks again.
    show = if which == "all" and socket.assigns.manager?, do: :all, else: :mine
    {:noreply, socket |> assign(:show, show) |> load_books()}
  end

  def handle_event("toggle_trash", _params, socket) do
    {:noreply, socket |> assign(:trashed, not socket.assigns.trashed) |> load_books()}
  end

  def handle_event("trash_book", %{"uuid" => uuid}, socket) do
    with {:ok, book} <- Books.fetch_book(scope(socket), uuid),
         {:ok, book} <- Books.trash_book(scope(socket), book) do
      Activity.log(socket, "book.trashed", "book", book.uuid)

      {:noreply,
       socket
       |> put_flash(
         :info,
         gettext("“%{title}” was moved to the trash.",
           title: Book.title_in(book, socket.assigns.viewing)
         )
       )
       |> load_books()}
    else
      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, Errors.message(reason)) |> load_books()}
    end
  end

  def handle_event("restore_book", %{"uuid" => uuid}, socket) do
    with {:ok, book} <- Books.fetch_book(scope(socket), uuid, include_trashed: true),
         {:ok, book} <- Books.restore_book(scope(socket), book) do
      Activity.log(socket, "book.restored", "book", book.uuid)

      {:noreply,
       socket
       |> put_flash(
         :info,
         gettext("“%{title}” was restored.", title: Book.title_in(book, socket.assigns.viewing))
       )
       |> load_books()}
    else
      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, Errors.message(reason)) |> load_books()}
    end
  end

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  defp load_books(socket) do
    %{show: show, trashed: trashed} = socket.assigns
    books = Books.list_books(scope(socket), show: show, trashed: trashed)

    # A book without cover artwork asks the database nothing.
    covers =
      for book <- books, front = Covers.front(scope(socket), book), into: %{} do
        {book.uuid, front}
      end

    assign(socket, books: books, covers: covers)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="flex flex-col px-4 py-6 gap-6">
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex flex-wrap items-center gap-2">
          <div :if={@manager?} class="join">
            <button
              type="button"
              phx-click="show"
              phx-value-which="mine"
              class={["btn btn-sm join-item", @show == :mine && "btn-active"]}
            >
              {gettext("My books")}
            </button>
            <button
              type="button"
              phx-click="show"
              phx-value-which="all"
              class={["btn btn-sm join-item", @show == :all && "btn-active"]}
            >
              {gettext("All books")}
            </button>
          </div>
          <button
            type="button"
            id="toggle-trash"
            phx-click="toggle_trash"
            class={["btn btn-sm btn-ghost", @trashed && "btn-active"]}
          >
            <.icon name="hero-trash" class="w-4 h-4" /> {gettext("Trash")}
          </button>
        </div>
        <.link id="new-book" navigate={Paths.new_book()} class="btn btn-primary btn-sm">
          <.icon name="hero-plus" class="w-4 h-4" /> {gettext("New book")}
        </.link>
      </div>

      <.empty_state
        :if={@books == [] and not @trashed}
        icon="hero-book-open"
        title={gettext("No books yet")}
        description={gettext("Books you create will be listed here.")}
      />
      <.empty_state
        :if={@books == [] and @trashed}
        icon="hero-trash"
        title={gettext("The trash is empty")}
      />

      <.table_default :if={@books != []} id="books">
        <.table_default_header>
          <.table_default_row>
            <.table_default_header_cell>{gettext("Title")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Chapters")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Your role")}</.table_default_header_cell>
            <.table_default_header_cell>{gettext("Last changed")}</.table_default_header_cell>
            <.table_default_header_cell></.table_default_header_cell>
          </.table_default_row>
        </.table_default_header>
        <.table_default_body>
          <.table_default_row :for={book <- @books} id={"book-#{book.uuid}"}>
            <.table_default_cell>
              <div class="flex items-center gap-3">
                <img
                  :if={cover = @covers[book.uuid]}
                  id={"cover-#{book.uuid}"}
                  src={cover.url}
                  alt=""
                  loading="lazy"
                  data-side={cover.side}
                  class={[
                    "h-12 w-8 shrink-0 rounded-sm border border-base-300 object-cover",
                    cover.side == :right && "object-right"
                  ]}
                />
                <.link
                  :if={!@trashed}
                  navigate={Paths.book(book.uuid)}
                  class="font-medium link-hover"
                >
                  {Book.title_in(book, @viewing)}
                </.link>
                <span :if={@trashed} class="font-medium">{Book.title_in(book, @viewing)}</span>
              </div>
            </.table_default_cell>
            <.table_default_cell>{book.chapter_count}</.table_default_cell>
            <.table_default_cell>
              <span class="badge badge-ghost badge-sm">{role_label(book.role)}</span>
            </.table_default_cell>
            <.table_default_cell>
              {Calendar.strftime(book.updated_at, "%Y-%m-%d %H:%M")}
            </.table_default_cell>
            <.table_default_cell class="text-right">
              <.link
                :if={!@trashed and Books.can?(book.role, :manage)}
                navigate={Paths.properties(book.uuid, from: :list)}
                class="btn btn-ghost btn-xs"
                aria-label={gettext("Properties")}
                title={gettext("Properties")}
              >
                <.icon name="hero-adjustments-horizontal" class="w-4 h-4" />
              </.link>
              <button
                :if={!@trashed and Books.can?(book.role, :manage)}
                type="button"
                phx-click="trash_book"
                phx-value-uuid={book.uuid}
                data-confirm={
                  gettext("Move “%{title}” to the trash? You can restore it later.",
                    title: Book.title_in(book, @viewing)
                  )
                }
                class="btn btn-ghost btn-xs text-error"
                aria-label={gettext("Move to trash")}
                title={gettext("Move to trash")}
              >
                <.icon name="hero-trash" class="w-4 h-4" />
              </button>
              <button
                :if={@trashed and Books.can?(book.role, :manage)}
                type="button"
                phx-click="restore_book"
                phx-value-uuid={book.uuid}
                class="btn btn-ghost btn-xs"
              >
                <.icon name="hero-arrow-uturn-left" class="w-4 h-4" /> {gettext("Restore")}
              </button>
            </.table_default_cell>
          </.table_default_row>
        </.table_default_body>
      </.table_default>
    </div>
    """
  end

  @doc "The translated name of a membership role."
  @spec role_label(String.t() | nil) :: String.t()
  def role_label("owner"), do: gettext("Owner")
  def role_label("editor"), do: gettext("Editor")
  def role_label("viewer"), do: gettext("Viewer")
  def role_label(_), do: ""
end
