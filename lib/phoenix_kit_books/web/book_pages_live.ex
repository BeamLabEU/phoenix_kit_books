defmodule PhoenixKitBooks.Web.BookPagesLive do
  @moduledoc """
  A book's pages (`/admin/books/:uuid/pages`): the book typeset for one of
  its PDF formats and shown a spread at a time.

  The page is for looking: how the text flows, where a chapter opens, how
  many pages a size comes to. A block on a page leads to the outline item it
  belongs to. The text is not edited here.

  The book's owner also gets two panels beside the spread: its page templates
  (`PhoenixKitBooks.Layout`), which say what stands in the header and footer
  of a page of text and of an opening page, and its text styles
  (`PhoenixKitBooks.Styles`). A change is stored at once and the book typeset
  again, so the spread shows what it did.

  The book is typeset in a task (`PhoenixKitBooks.Pages.typeset/2`) when the
  page opens, when another format is chosen, and when anyone changes the
  book. The result stays in this process; the address carries the format and
  the page number, so a spread can be linked to.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  import PhoenixKitBooks.Web.BookHeader

  alias PhoenixKitBooks.{Books, Chapters, Editions, Errors, Events, Formats, Layout, Pages}
  alias PhoenixKitBooks.{Paths, Styles}
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitBooks.Web.{Activity, BookForm}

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
       templates: Layout.defaults(),
       master: "body",
       styles: Styles.defaults(),
       panel: "templates",
       latest: %{},
       generating: false,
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

  def handle_event("master", %{"master" => master}, socket) do
    if master in Layout.masters(),
      do: {:noreply, assign(socket, master: master)},
      else: {:noreply, socket}
  end

  def handle_event("layout", %{"master" => master} = params, socket) do
    %{book: book, templates: layout} = socket.assigns
    scope = socket.assigns[:phoenix_kit_current_scope]

    with {:ok, layout} <- Layout.cast(layout, master, Map.get(params, "layout", %{})),
         {:ok, book} <- Layout.put(scope, book, layout) do
      Activity.log(socket, "book.layout_changed", "book", book.uuid, %{master: master})
      Events.book_changed(book.uuid)
      {:noreply, socket |> assign(book: book, templates: Layout.read(book)) |> typeset()}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, Errors.message(reason))}
    end
  end

  def handle_event("generate", _params, %{assigns: %{generating: false, format: %{}}} = socket) do
    %{book: book, format: format} = socket.assigns
    scope = socket.assigns[:phoenix_kit_current_scope]

    {:noreply,
     socket
     |> assign(generating: true)
     |> start_async(:generate, fn -> Editions.generate(scope, book, format) end)}
  end

  def handle_event("panel", %{"panel" => panel}, socket) when panel in ["templates", "styles"] do
    {:noreply, assign(socket, panel: panel)}
  end

  def handle_event("styles", %{"styles" => params}, socket) do
    %{book: book, styles: styles} = socket.assigns
    scope = socket.assigns[:phoenix_kit_current_scope]

    with {:ok, styles} <- Styles.cast(styles, params),
         {:ok, book} <- Styles.put(scope, book, styles) do
      Activity.log(socket, "book.styles_changed", "book", book.uuid, %{})
      Events.book_changed(book.uuid)
      {:noreply, socket |> assign(book: book, styles: Styles.read(book)) |> typeset()}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, Errors.message(reason))}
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

  def handle_async(:generate, {:ok, {:ok, edition}}, socket) do
    book = socket.assigns.book

    Activity.log(socket, "format.generated", "format", edition.format_uuid, %{
      book_uuid: book.uuid,
      file_uuid: edition.file_uuid
    })

    {:noreply,
     socket
     |> assign(
       generating: false,
       latest: Map.put(socket.assigns.latest, edition.format_uuid, edition)
     )
     |> put_flash(:info, gettext("The PDF was generated and kept in the book's media."))}
  end

  def handle_async(:generate, {:ok, {:error, reason}}, socket) do
    {:noreply, socket |> assign(generating: false) |> put_flash(:error, Errors.message(reason))}
  end

  def handle_async(:generate, {:exit, _reason}, socket) do
    {:noreply,
     socket |> assign(generating: false) |> put_flash(:error, Errors.message(:edition_storage))}
  end

  def handle_async(:typeset, {:exit, _reason}, socket) do
    {:noreply, assign(socket, typesetting: false, error: Errors.message({:typeset, ""}))}
  end

  # ── Loading ────────────────────────────────────────────────────────

  # The newest generated file of each format.
  defp latest(scope, book) do
    scope
    |> Editions.list(book)
    |> Enum.reverse()
    |> Map.new(&{&1.format_uuid, &1})
  end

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
          templates: Layout.read(book),
          styles: Styles.read(book),
          latest: latest(scope, book),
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
    %{formats: formats, format: current} = socket.assigns
    format = Enum.find(formats, &(&1.uuid == uuid)) || List.first(formats)

    cond do
      is_nil(format) ->
        assign(socket, format: nil, pages: nil, spread: [], typesetting: false, error: nil)

      current && current.uuid == format.uuid && current.updated_at == format.updated_at ->
        socket

      not connected?(socket) ->
        assign(socket, format: format, typesetting: true)

      true ->
        socket |> assign(format: format) |> typeset()
    end
  end

  # A task started while another runs replaces it: the earlier result is
  # dropped by LiveView.
  defp typeset(%{assigns: %{book: book, format: format}} = socket) when not is_nil(format) do
    socket
    |> assign(typesetting: true, error: nil)
    |> start_async(:typeset, fn -> {format.uuid, Pages.typeset(book, format)} end)
  end

  defp typeset(socket), do: socket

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

  defp master_label("body"), do: gettext("Text pages")
  defp master_label("opening"), do: gettext("Opening pages")

  defp area_label("header"), do: gettext("Header")
  defp area_label("footer"), do: gettext("Footer")

  defp side_label("verso"), do: gettext("Left page")
  defp side_label("recto"), do: gettext("Right page")

  defp slot_label("left"), do: gettext("Left")
  defp slot_label("center"), do: gettext("Centre")
  defp slot_label("right"), do: gettext("Right")

  defp kind_label("none"), do: gettext("Nothing")
  defp kind_label("page"), do: gettext("Page number")
  defp kind_label("title"), do: gettext("Book title")
  defp kind_label("chapter"), do: gettext("Chapter title")
  defp kind_label("author"), do: gettext("Authors")
  defp kind_label("text"), do: gettext("Your own text")

  defp style_groups do
    [
      {gettext("Text"), ~w(font size leading align paragraphs hyphenate)},
      {gettext("Headings"), ~w(heading_font)},
      {gettext("Chapter opening"),
       ~w(opening_title opening_align opening_number opening_sink opening_page)}
    ]
  end

  # A typeface is chosen from groups; every other choice from a plain list.
  defp font_groups(option) when option in ["font", "heading_font"], do: Styles.fonts()
  defp font_groups(_option), do: []

  defp plain_choices("font"), do: []
  defp plain_choices("heading_font"), do: ["same"]
  defp plain_choices(option), do: Styles.choices(option)

  defp font_kind(:serif), do: gettext("Serif")
  defp font_kind(:sans), do: gettext("Sans-serif")

  defp option_label("font"), do: gettext("Typeface")
  defp option_label("size"), do: gettext("Size")
  defp option_label("leading"), do: gettext("Line spacing")
  defp option_label("align"), do: gettext("Alignment")
  defp option_label("paragraphs"), do: gettext("Paragraphs")
  defp option_label("hyphenate"), do: gettext("Hyphenate words")
  defp option_label("heading_font"), do: gettext("Typeface")
  defp option_label("opening_title"), do: gettext("Title size")
  defp option_label("opening_align"), do: gettext("Title position")
  defp option_label("opening_number"), do: gettext("Show the chapter number")
  defp option_label("opening_sink"), do: gettext("Space above")
  defp option_label("opening_page"), do: gettext("Starts on")

  defp choice_label("size", size), do: gettext("%{size} pt", size: size)
  defp choice_label("heading_font", "same"), do: gettext("Same as the text")
  defp choice_label("leading", "tight"), do: gettext("Tight")
  defp choice_label("leading", "normal"), do: gettext("Normal")
  defp choice_label("leading", "loose"), do: gettext("Loose")
  defp choice_label("align", "justify"), do: gettext("Justified")
  defp choice_label("align", "left"), do: gettext("Left, ragged right")
  defp choice_label("paragraphs", "indent"), do: gettext("First line indented")
  defp choice_label("paragraphs", "space"), do: gettext("Space between")
  defp choice_label("opening_title", "small"), do: gettext("Small")
  defp choice_label("opening_title", "medium"), do: gettext("Medium")
  defp choice_label("opening_title", "large"), do: gettext("Large")
  defp choice_label("opening_align", "left"), do: gettext("Left")
  defp choice_label("opening_align", "center"), do: gettext("Centre")
  defp choice_label("opening_sink", "none"), do: gettext("None")
  defp choice_label("opening_sink", "small"), do: gettext("Small")
  defp choice_label("opening_sink", "large"), do: gettext("Large")
  defp choice_label("opening_page", "any"), do: gettext("The next page")
  defp choice_label("opening_page", "right"), do: gettext("A right-hand page")
  # A typeface is shown by its own name.
  defp choice_label(_option, choice), do: choice

  # A format whose pages do not face sets every page as a right-hand page.
  defp sides(%{facing: true}), do: Layout.sides()
  defp sides(_pages), do: ["recto"]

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

        <div class="order-last ml-auto flex items-center gap-2">
          <a
            :if={@latest[@format.uuid]}
            id="pages-open"
            href={@latest[@format.uuid].open_url}
            target="_blank"
            rel="noopener"
            class="btn btn-sm btn-ghost"
            title={@latest[@format.uuid].name}
          >
            <.icon name="hero-arrow-top-right-on-square" class="size-4" /> {gettext("Open")}
          </a>
          <a
            :if={@latest[@format.uuid]}
            id="pages-download"
            href={@latest[@format.uuid].url}
            download={@latest[@format.uuid].name}
            class="btn btn-sm btn-ghost"
            title={@latest[@format.uuid].name}
          >
            <.icon name="hero-arrow-down-tray" class="size-4" /> {gettext("Download")}
          </a>
          <button
            :if={Books.can?(@book.role, :write)}
            id="pages-generate"
            type="button"
            phx-click="generate"
            disabled={@generating}
            class="btn btn-sm"
          >
            <span :if={@generating} class="loading loading-spinner loading-xs"></span>
            <.icon :if={!@generating} name="hero-document-arrow-down" class="size-4" />
            {gettext("Generate PDF")}
          </button>
        </div>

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

      <div class="flex flex-col gap-6 xl:flex-row xl:items-start">
        <section
          :if={@pages && @spread != []}
          id="pages-spread"
          aria-label={spread_label(@spread)}
          class="flex min-w-0 flex-1 justify-center rounded-box bg-base-200 p-4 sm:p-8"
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

        <aside
          :if={@pages && Books.can?(@book.role, :manage)}
          id="pages-layout"
          class="flex w-full shrink-0 flex-col gap-4 xl:w-80"
        >
          <div id="layout-panels" role="tablist" class="tabs tabs-border">
            <button
              :for={
                {panel, label} <- [
                  {"templates", gettext("Page templates")},
                  {"styles", gettext("Text styles")}
                ]
              }
              type="button"
              role="tab"
              aria-selected={to_string(panel == @panel)}
              class={["tab", panel == @panel && "tab-active"]}
              phx-click="panel"
              phx-value-panel={panel}
            >
              {label}
            </button>
          </div>

          <form
            :if={@panel == "styles"}
            id="styles-form"
            phx-change="styles"
            phx-submit="styles"
            class="flex flex-col gap-4"
          >
            <p class="text-sm text-base-content/70">
              {gettext("How the text is set, in every format of this book.")}
            </p>
            <fieldset :for={{group, options} <- style_groups()} class="flex flex-col gap-2">
              <legend class="text-sm font-medium">{group}</legend>
              <div :for={option <- options}>
                <label :if={Styles.switch?(option)} class="flex items-center gap-2 text-sm">
                  <input type="hidden" name={"styles[#{option}]"} value="false" />
                  <input
                    id={"styles-#{option}"}
                    type="checkbox"
                    name={"styles[#{option}]"}
                    value="true"
                    checked={@styles[option]}
                    class="checkbox checkbox-sm"
                  />
                  {option_label(option)}
                </label>
                <label :if={!Styles.switch?(option)} class="flex items-center gap-2 text-sm">
                  <span class="w-28 shrink-0 text-base-content/70">{option_label(option)}</span>
                  <select
                    id={"styles-#{option}"}
                    name={"styles[#{option}]"}
                    class="select select-sm min-w-0 flex-1"
                  >
                    <option
                      :for={choice <- plain_choices(option)}
                      value={choice}
                      selected={choice == @styles[option]}
                    >
                      {choice_label(option, choice)}
                    </option>
                    <optgroup :for={{kind, fonts} <- font_groups(option)} label={font_kind(kind)}>
                      <option :for={font <- fonts} value={font} selected={font == @styles[option]}>
                        {font}
                      </option>
                    </optgroup>
                  </select>
                </label>
              </div>
            </fieldset>
          </form>

          <p :if={@panel == "templates"} class="text-sm text-base-content/70">
            {gettext("What stands at the top and bottom of a page, in every PDF of this book.")}
          </p>

          <div
            :if={@panel == "templates"}
            id="layout-masters"
            role="tablist"
            class="tabs tabs-box tabs-sm"
          >
            <button
              :for={master <- Layout.masters()}
              type="button"
              role="tab"
              aria-selected={to_string(master == @master)}
              class={["tab", master == @master && "tab-active"]}
              phx-click="master"
              phx-value-master={master}
            >
              {master_label(master)}
            </button>
          </div>

          <form
            :if={@panel == "templates"}
            id="layout-form"
            phx-change="layout"
            phx-submit="layout"
            class="flex flex-col gap-4"
          >
            <input type="hidden" name="master" value={@master} />
            <fieldset :for={area <- Layout.areas()} class="flex flex-col gap-3">
              <legend class="text-sm font-medium">{area_label(area)}</legend>
              <div :for={side <- sides(@pages)} class="flex flex-col gap-1">
                <span :if={@pages.facing} class="text-xs text-base-content/60">
                  {side_label(side)}
                </span>
                <div
                  :for={
                    {slot, value} <-
                      Enum.map(Layout.slots(), &{&1, @templates["masters"][@master][area][side][&1]})
                  }
                  class="flex flex-col gap-1"
                >
                  <label class="flex items-center gap-2 text-sm">
                    <span class="w-14 shrink-0 text-base-content/70">{slot_label(slot)}</span>
                    <select
                      id={"layout-#{@master}-#{area}-#{side}-#{slot}"}
                      name={"layout[#{area}][#{side}][#{slot}][kind]"}
                      class="select select-sm min-w-0 flex-1"
                    >
                      <option
                        :for={kind <- Layout.kinds()}
                        value={kind}
                        selected={kind == value["kind"]}
                      >
                        {kind_label(kind)}
                      </option>
                    </select>
                  </label>
                  <input
                    :if={value["kind"] == "text"}
                    id={"layout-#{@master}-#{area}-#{side}-#{slot}-text"}
                    type="text"
                    name={"layout[#{area}][#{side}][#{slot}][text]"}
                    value={value["text"]}
                    maxlength="200"
                    phx-debounce="600"
                    aria-label={gettext("Text")}
                    class="input input-sm ml-16"
                  />
                </div>
              </div>
            </fieldset>
          </form>
        </aside>
      </div>
    </div>
    """
  end
end
