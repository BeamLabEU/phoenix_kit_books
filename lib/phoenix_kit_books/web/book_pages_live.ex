defmodule PhoenixKitBooks.Web.BookPagesLive do
  @moduledoc """
  A book's pages (`/admin/books/:uuid/pages`): the book typeset for one of
  its PDF formats and shown a spread at a time.

  The page is for looking: how the text flows, where a chapter opens, how
  many pages a size comes to. Nothing is edited here. A block on a page
  leads to the outline item it belongs to.

  The book is typeset in a task (`PhoenixKitBooks.Pages.typeset/2`) when the
  page opens, when another format is chosen, and when anyone changes the
  book. The result stays in this process; the address carries the format and
  the page number, so a spread can be linked to.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  import PhoenixKitBooks.Web.BookHeader

  alias PhoenixKitBooks.{Books, Chapters, Errors, Events, Formats, Pages, Paths}
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitBooks.Web.BookForm

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Pages"),
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       book: nil,
       chapters: [],
       formats: [],
       format: nil,
       pages: nil,
       typesetting: false,
       error: nil,
       number: 1,
       spread: [],
       subscribed: nil
     )}
  end

  @impl true
  def handle_params(%{"uuid" => uuid} = params, _uri, socket) do
    socket =
      if socket.assigns.book && socket.assigns.book.uuid == uuid,
        do: socket,
        else: load(socket, uuid)

    {:noreply, socket |> put_format(params["format"]) |> put_number(params["page"])}
  end

  @impl true
  def handle_event("format", %{"format" => uuid}, socket) when is_binary(uuid) do
    {:noreply, push_patch(socket, to: Paths.pages(socket.assigns.book.uuid, format: uuid))}
  end

  def handle_event("page", %{"page" => text}, socket) when is_binary(text) do
    number =
      case Integer.parse(text) do
        {number, _} -> number
        :error -> socket.assigns.number
      end

    {:noreply, turn(socket, number)}
  end

  def handle_event("turn", %{"to" => to}, socket) do
    case {to, socket.assigns.spread} do
      {"previous", [%{number: first} | _]} -> {:noreply, turn(socket, first - 1)}
      {"next", [_ | _] = spread} -> {:noreply, turn(socket, List.last(spread).number + 1)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("open", %{"id" => id}, socket) do
    with %Pages{} = pages <- socket.assigns.pages,
         item_uuid when is_binary(item_uuid) <- Pages.target(pages, id),
         %Chapter{} = item <- Enum.find(socket.assigns.chapters, &(&1.uuid == item_uuid)) do
      {:noreply, push_navigate(socket, to: item_path(socket.assigns.book, item))}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_info({event, payload}, socket)
      when event in [:books_chapter_saved, :books_book_changed] do
    if Events.own?(payload) or is_nil(socket.assigns.book) do
      {:noreply, socket}
    else
      uuid = socket.assigns.book.uuid
      format = socket.assigns.format && socket.assigns.format.uuid

      {:noreply,
       socket |> load(uuid) |> assign(format: nil) |> put_format(format) |> put_number(nil)}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:typeset, {:ok, {format_uuid, result}}, socket) do
    # A result for a format the reader has since left is not shown.
    if socket.assigns.format && socket.assigns.format.uuid == format_uuid do
      case result do
        {:ok, pages} ->
          {:noreply,
           socket |> assign(pages: pages, typesetting: false, error: nil) |> put_number(nil)}

        {:error, reason} ->
          {:noreply, assign(socket, typesetting: false, error: Errors.message(reason))}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_async(:typeset, {:exit, _reason}, socket) do
    {:noreply, assign(socket, typesetting: false, error: Errors.message({:typeset, ""}))}
  end

  # ── Loading ────────────────────────────────────────────────────────

  defp load(socket, uuid) do
    scope = socket.assigns[:phoenix_kit_current_scope]

    case Books.fetch_book(scope, uuid) do
      {:ok, book} ->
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
          formats: book |> Formats.list() |> Enum.filter(&(&1.kind == "pdf")),
          subscribed: subscribed,
          page_title: gettext("Pages"),
          page_crumbs: [
            %{
              label: Book.title_in(book, BookForm.viewing_language()),
              path: Paths.book(book.uuid)
            }
          ]
        )

      {:error, _reason} ->
        socket
        |> put_flash(:error, Errors.message(:not_found))
        |> push_navigate(to: Paths.index())
    end
  end

  # The format the address names, or the book's first PDF. Choosing another
  # one, or having none chosen yet, typesets the book again.
  defp put_format(%{assigns: %{book: nil}} = socket, _uuid), do: socket

  defp put_format(socket, uuid) do
    %{formats: formats, format: current, book: book} = socket.assigns
    format = Enum.find(formats, &(&1.uuid == uuid)) || List.first(formats)

    cond do
      is_nil(format) ->
        assign(socket, format: nil, pages: nil, spread: [], typesetting: false, error: nil)

      current && current.uuid == format.uuid && current.updated_at == format.updated_at ->
        socket

      not connected?(socket) ->
        assign(socket, format: format, typesetting: true)

      true ->
        socket
        |> assign(format: format, typesetting: true, error: nil)
        |> start_async(:typeset, fn -> {format.uuid, Pages.typeset(book, format)} end)
    end
  end

  # `nil` keeps the page the reader is on, as far as the book still has it.
  defp put_number(%{assigns: %{pages: nil}} = socket, text) do
    assign(socket, number: parse_number(text, socket.assigns.number), spread: [])
  end

  defp put_number(%{assigns: %{pages: pages}} = socket, text) do
    numbers = Pages.spread(pages, parse_number(text, socket.assigns.number))

    spread =
      for number <- numbers, {:ok, page} <- [Pages.page(pages, number)] do
        page
      end

    assign(socket, number: List.first(numbers, 1), spread: spread)
  end

  defp parse_number(text, current) when is_binary(text) do
    case Integer.parse(text) do
      {number, ""} when number >= 1 -> number
      _ -> current
    end
  end

  defp parse_number(_text, current), do: current

  defp turn(socket, number) do
    %{book: book, format: format, pages: pages} = socket.assigns

    if pages && format do
      number = number |> max(1) |> min(max(pages.count, 1))
      push_patch(socket, to: Paths.pages(book.uuid, format: format.uuid, page: number))
    else
      socket
    end
  end

  defp item_path(book, %{kind: "gallery"} = item), do: Paths.gallery(book.uuid, item.uuid)

  defp item_path(book, %{kind: kind} = item) when kind in ["title_page", "copyright_page"] do
    section = if kind == "title_page", do: "title", else: "copyright"

    if Books.can?(book.role, :manage),
      do: Paths.property_section(book.uuid, section),
      else: Paths.outline_item(book.uuid, item.uuid)
  end

  defp item_path(book, item) do
    if Chapter.generated?(item),
      do: Paths.outline_item(book.uuid, item.uuid),
      else: Paths.chapter(book.uuid, item.uuid)
  end

  # ── Rendering ──────────────────────────────────────────────────────

  defp format_label(format) do
    {width, height} = format |> Formats.settings() |> Formats.page_size()
    size = "#{div(width, 1000)} × #{div(height, 1000)} mm"
    if format.name in [nil, ""], do: size, else: "#{format.name} · #{size}"
  end

  defp spread_label([%{number: number}]), do: gettext("Page %{number}", number: number)

  defp spread_label([%{number: first} | _] = spread),
    do: gettext("Pages %{first}–%{last}", first: first, last: List.last(spread).number)

  defp spread_label([]), do: ""

  defp item_title(chapters, uuid) do
    case Enum.find(chapters, &(&1.uuid == uuid)) do
      nil -> ""
      item -> item.title
    end
  end

  # With facing pages the first page is a right-hand page: an empty left
  # half keeps it where it will be in the book.
  defp lone_right?(%Pages{facing: true}, [%{number: 1}]), do: true
  defp lone_right?(_pages, _spread), do: false

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@book} class="flex flex-col px-4 py-6 gap-6">
      <.book_header book={@book} chapters={@chapters} active={:pages} />

      <.empty_state
        :if={@formats == []}
        icon="hero-document"
        title={gettext("This book has no PDF format yet")}
        description={gettext("Pages are drawn for a page size. Add a PDF on the Formats tab.")}
      >
        <.link navigate={Paths.formats(@book.uuid)} class="btn btn-primary btn-sm">
          {gettext("Open Formats")}
        </.link>
      </.empty_state>

      <div :if={@format} id="pages-bar" class="flex flex-wrap items-center gap-x-4 gap-y-2">
        <form id="pages-format" phx-change="format">
          <label class="sr-only" for="pages-format-select">{gettext("Format")}</label>
          <select id="pages-format-select" name="format" class="select select-sm">
            <option
              :for={format <- @formats}
              value={format.uuid}
              selected={format.uuid == @format.uuid}
            >
              {format_label(format)}
            </option>
          </select>
        </form>

        <div :if={@pages} class="flex items-center gap-2">
          <button
            type="button"
            id="pages-previous"
            class="btn btn-sm btn-ghost btn-square"
            phx-click="turn"
            phx-value-to="previous"
            disabled={@number <= 1}
            aria-label={gettext("Previous pages")}
          >
            <.icon name="hero-chevron-left" class="size-4" />
          </button>
          <form id="pages-number" phx-submit="page" class="flex items-center gap-2 text-sm">
            <label class="sr-only" for="pages-number-input">{gettext("Go to page")}</label>
            <input
              id="pages-number-input"
              type="number"
              name="page"
              min="1"
              max={@pages.count}
              value={@number}
              class="input input-sm w-20"
            />
            <span id="pages-count" class="text-base-content/70">
              {ngettext("of %{count} page", "of %{count} pages", @pages.count)}
            </span>
          </form>
          <button
            type="button"
            id="pages-next"
            class="btn btn-sm btn-ghost btn-square"
            phx-click="turn"
            phx-value-to="next"
            disabled={@spread == [] or List.last(@spread).number >= @pages.count}
            aria-label={gettext("Next pages")}
          >
            <.icon name="hero-chevron-right" class="size-4" />
          </button>
        </div>

        <span :if={@typesetting} id="pages-typesetting" class="flex items-center gap-2 text-sm">
          <span class="loading loading-spinner loading-sm"></span>
          {gettext("Typesetting…")}
        </span>
      </div>

      <p :if={@error} id="pages-error" role="alert" class="alert alert-error">{@error}</p>

      <section
        :if={@pages && @spread != []}
        id="pages-spread"
        aria-label={spread_label(@spread)}
        class="flex justify-center rounded-box bg-base-200 p-4 sm:p-8"
      >
        <div :if={lone_right?(@pages, @spread)} class="w-full max-w-xl" aria-hidden="true"></div>
        <div
          :for={page <- @spread}
          id={"page-#{page.number}"}
          class="relative w-full max-w-xl bg-white shadow-lg ring-1 ring-black/10 [&>svg]:block [&>svg]:h-auto [&>svg]:w-full"
        >
          {Phoenix.HTML.raw(page.svg)}
          <svg
            viewBox={"0 0 #{@pages.width} #{@pages.height}"}
            class="absolute inset-0"
            role="group"
            aria-label={gettext("Blocks on page %{number}", number: page.number)}
          >
            <rect
              :for={mark <- page.marks}
              id={"mark-#{page.number}-#{mark.id}"}
              x={mark.x - 3}
              y={mark.y - 2}
              width={mark.width + 6}
              height={mark.height + 4}
              rx="2"
              class="cursor-pointer fill-transparent hover:fill-primary/15"
              phx-click="open"
              phx-value-id={mark.id}
            >
              <title>{item_title(@chapters, mark.item)}</title>
            </rect>
          </svg>
        </div>
      </section>
    </div>
    """
  end
end
