defmodule PhoenixKitBooks.Web.BookCoverLive do
  @moduledoc """
  A book's cover (`/admin/books/:uuid/cover`): the artwork the author
  brings, and the page a printer takes, shown for one of the book's PDF
  formats with the guides a designer works to.

  The artwork is two images with a spine set between them, or one image
  from the back to the front. The page's size comes from the format and the
  number of pages the book has in it, so the book is typeset for the count
  before the cover is drawn; both happen off the page's process.

  Every member sees the cover; whoever may write the book changes it.
  """

  use PhoenixKitWeb, :live_view
  use PhoenixKitWeb.Components.MediaBrowser.Embed
  use Gettext, backend: PhoenixKitBooks.Gettext

  import PhoenixKitBooks.Web.BookHeader

  alias PhoenixKitBooks.{
    Books,
    Chapters,
    Covers,
    Editions,
    Errors,
    Events,
    Formats,
    Galleries,
    Pages,
    Paths,
    Preflight,
    Units
  }

  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.{Activity, BookForm}
  alias PhoenixKitWeb.Components.MediaBrowser

  # The picker's component id: its messages to this page carry it.
  @picker "cover-picker"
  @ppi 300
  # What a paperback is bound from where the format names no printer: no
  # print-on-demand press glues a spine around fewer pages than about this.
  @least_pages 24

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Cover"),
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       book: nil,
       chapters: [],
       formats: [],
       format: nil,
       units: "metric",
       cover: Covers.read(%Book{}),
       thumbs: %{},
       drawn: nil,
       drawing: false,
       making: false,
       picking: nil,
       library: nil,
       uploading: false,
       can_write: false,
       subscribed: nil
     )}
  end

  @impl true
  def handle_params(%{"uuid" => uuid}, _uri, socket), do: {:noreply, load(socket, uuid)}

  @impl true
  def handle_info({event, payload}, socket)
      when event in [:books_chapter_saved, :books_book_changed] do
    if Events.own?(payload) or is_nil(socket.assigns.book),
      do: {:noreply, socket},
      else: {:noreply, load(socket, socket.assigns.book.uuid)}
  end

  # The picker reports to this page: the image goes into the place the
  # picker was opened for, through the same checked write as every change.
  def handle_info({MediaBrowser, @picker, {:picked, ids}}, socket) do
    slot = socket.assigns.picking
    socket = close_picker(socket)

    case ids do
      [id | _] when is_binary(slot) ->
        {:noreply, write(socket, &Covers.set_image(&1, &2, slot, id))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_info({MediaBrowser, @picker, :pick_cancelled}, socket),
    do: {:noreply, close_picker(socket)}

  def handle_info({MediaBrowser, @picker, {:picker_uploading, busy}}, socket),
    do: {:noreply, assign(socket, uploading: busy == true)}

  # A browser that is no longer rendered must not be sent uploads.
  defp close_picker(%{assigns: %{picking: slot}} = socket) when is_binary(slot) do
    MediaBrowser.unregister_browser(@picker)
    assign(socket, picking: nil, library: nil, uploading: false)
  end

  defp close_picker(socket), do: socket

  @impl true
  def handle_async(:draw, {:ok, {:ok, drawn}}, socket),
    do: {:noreply, assign(socket, drawn: drawn, drawing: false)}

  def handle_async(:draw, {:ok, {:error, reason}}, socket) do
    {:noreply,
     socket |> assign(drawn: nil, drawing: false) |> put_flash(:error, Errors.message(reason))}
  end

  def handle_async(:draw, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(drawn: nil, drawing: false)
     |> put_flash(:error, Errors.message({:typeset, ""}))}
  end

  def handle_async(:template, {:ok, {:ok, _edition}}, socket) do
    {:noreply,
     socket
     |> assign(making: false)
     |> put_flash(:info, gettext("The template was generated and kept in the book's media."))}
  end

  def handle_async(:template, {:ok, {:error, reason}}, socket),
    do: {:noreply, socket |> assign(making: false) |> put_flash(:error, Errors.message(reason))}

  def handle_async(:template, {:exit, _reason}, socket) do
    {:noreply,
     socket |> assign(making: false) |> put_flash(:error, Errors.message(:edition_storage))}
  end

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  defp load(socket, uuid) do
    case Books.fetch_book(scope(socket), uuid) do
      {:ok, book} ->
        subscribed =
          if connected?(socket) and socket.assigns.subscribed != book.uuid do
            Events.subscribe(book.uuid)
            book.uuid
          else
            socket.assigns.subscribed
          end

        formats = book |> Formats.list() |> Enum.filter(&(&1.kind == "pdf"))
        chosen = socket.assigns.format && socket.assigns.format.uuid

        socket
        |> assign(
          book: book,
          chapters: Chapters.list_chapters(book),
          formats: formats,
          format: Enum.find(formats, List.first(formats), &(&1.uuid == chosen)),
          units: Formats.units(book),
          can_write: Books.can?(book.role, :write),
          subscribed: subscribed,
          page_crumbs: [
            %{
              label: Book.title_in(book, BookForm.viewing_language()),
              path: Paths.book(book.uuid)
            }
          ]
        )
        |> shown()
        |> draw(nil)

      {:error, _} ->
        socket
        |> put_flash(:error, Errors.message(:not_found))
        |> push_navigate(to: Paths.index())
    end
  end

  # The cover as stored, and a small picture of each of its images.
  defp shown(socket) do
    %{book: book} = socket.assigns
    cover = Covers.read(book)
    files = Galleries.library_images(scope(socket), book, Covers.files(cover))
    by_uuid = Map.new(files, &{&1.uuid, &1})

    thumbs =
      for slot <- Covers.slots(), file = by_uuid[cover[slot]], into: %{}, do: {slot, file}

    assign(socket, cover: cover, thumbs: thumbs)
  end

  # Draws the cover for the chosen format. The book is typeset for its
  # number of pages unless `pages` is already known.
  defp draw(%{assigns: %{format: nil}} = socket, _pages),
    do: assign(socket, drawn: nil, drawing: false)

  defp draw(socket, pages) do
    %{book: book, format: format} = socket.assigns
    # Gettext's language is the process's: the words are found here.
    labels = %{barcode: gettext("Barcode")}

    if connected?(socket) do
      socket
      |> assign(drawing: true)
      |> start_async(:draw, fn -> drawn(book, format, pages, labels) end)
    else
      socket
    end
  end

  defp drawn(book, format, pages, labels) do
    with {:ok, pages} <- if(pages, do: {:ok, pages}, else: Pages.count(book, format)),
         {:ok, svg} <- Covers.preview(book, format, pages, labels: labels) do
      cover = Covers.read(book)
      geometry = Covers.geometry(Formats.settings(format), pages)

      spine =
        case Covers.image_sizes(book, cover) do
          %{"wrap" => size} -> Covers.drawn_spine(geometry, size)
          _ -> nil
        end

      {:ok,
       %{
         format: format.uuid,
         pages: pages,
         geometry: geometry,
         bound: Preflight.page_range(Formats.settings(format)),
         svg: scalable(svg),
         resolutions: Covers.resolutions(book, cover, geometry),
         spine: spine
       }}
    end
  end

  # Without the fixed size on the root element, the image fills its box.
  defp scalable(svg) do
    String.replace(svg, ~r/\A<svg\b[^>]*>/, fn root ->
      String.replace(root, ~r/\s(?:width|height)="[^"]*"/, "")
    end)
  end

  # A change by whoever may write, then the page as it now is.
  defp write(socket, change) do
    %{book: book} = socket.assigns

    case change.(scope(socket), book) do
      {:ok, book} ->
        Activity.log(socket, "cover.changed", "book", book.uuid, %{})
        Events.book_changed(book.uuid)
        pages = socket.assigns.drawn && socket.assigns.drawn.pages

        socket
        |> assign(book: %{book | role: socket.assigns.book.role})
        |> shown()
        |> draw(pages)

      {:error, reason} ->
        socket |> put_flash(:error, Errors.message(reason)) |> load(book.uuid)
    end
  end

  # ── Events ─────────────────────────────────────────────────────────

  @impl true
  def handle_event("format", %{"format" => uuid}, socket) do
    case Enum.find(socket.assigns.formats, &(&1.uuid == uuid)) do
      nil -> {:noreply, socket}
      format -> {:noreply, socket |> assign(format: format, drawn: nil) |> draw(nil)}
    end
  end

  def handle_event("change", %{"cover" => params}, %{assigns: %{can_write: true}} = socket)
      when is_map(params) do
    {:noreply, write(socket, &Covers.change(&1, &2, params))}
  end

  def handle_event("pick", %{"slot" => slot}, %{assigns: %{can_write: true}} = socket) do
    scope = scope(socket)

    with true <- slot in Covers.slots(),
         {:ok, book} <- Books.fetch_book(scope, socket.assigns.book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, library} <- Galleries.library(scope, book, create: true) do
      {:noreply, assign(socket, picking: slot, library: library)}
    else
      {:error, reason} -> {:noreply, put_flash(socket, :error, Errors.message(reason))}
      false -> {:noreply, socket}
    end
  end

  def handle_event("clear", %{"slot" => slot}, %{assigns: %{can_write: true}} = socket) do
    if slot in Covers.slots(),
      do: {:noreply, write(socket, &Covers.set_image(&1, &2, slot, nil))},
      else: {:noreply, socket}
  end

  # Closing the dialog while a file is on its way would drop the upload.
  def handle_event("close", _, %{assigns: %{uploading: true}} = socket), do: {:noreply, socket}
  def handle_event("close", _, socket), do: {:noreply, close_picker(socket)}

  def handle_event("template", _, %{assigns: %{can_write: true, making: false}} = socket) do
    %{book: book, format: format} = socket.assigns
    scope = scope(socket)
    labels = %{barcode: gettext("Barcode")}

    if format do
      {:noreply,
       socket
       |> assign(making: true)
       |> start_async(:template, fn ->
         Editions.generate_cover(scope, book, format, template: true, labels: labels)
       end)}
    else
      {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # ── Words ──────────────────────────────────────────────────────────

  defp slot_label("front"), do: gettext("Front cover")
  defp slot_label("back"), do: gettext("Back cover")
  defp slot_label("wrap"), do: gettext("Whole cover")

  defp format_label(format, units) do
    settings = Formats.settings(format)
    {width, height} = Formats.page_size(settings)

    size =
      "#{Units.show(width, units)} × #{Units.show(height, units)} #{Units.abbreviation(units)}"

    if format.name in [nil, ""], do: size, else: "#{format.name} (#{size})"
  end

  defp span(micrometres, units),
    do: "#{Units.show(micrometres, units)} #{Units.abbreviation(units)}"

  defp area(width, height, units),
    do: "#{Units.show(width, units)} × #{Units.show(height, units)} #{Units.abbreviation(units)}"

  defp pixels(width, height),
    do: "#{round(width / 25_400 * @ppi)} × #{round(height / 25_400 * @ppi)} px"

  defp shown_slots(%{"mode" => "one"}), do: ["wrap"]
  defp shown_slots(_cover), do: ~w(front back)

  # ── Page ───────────────────────────────────────────────────────────

  @impl true
  def render(assigns) do
    assigns = assign(assigns, picker: @picker, ppi: @ppi, least_pages: @least_pages)

    ~H"""
    <div :if={@book} class="flex flex-col px-4 py-6 gap-6">
      <.book_header book={@book} chapters={@chapters} active={:cover} />

      <div class="flex flex-col gap-6 xl:flex-row xl:items-start">
        <section id="cover-preview" class="min-w-0 flex-1">
          <.empty_state
            :if={@formats == []}
            icon="hero-rectangle-stack"
            title={gettext("The cover's size comes from a PDF format")}
            description={
              gettext(
                "Add a PDF format on the Formats tab: the cover is as wide as two of its pages and the spine between them."
              )
            }
          />

          <div :if={@format} class="flex flex-col gap-3">
            <div class="flex flex-wrap items-end justify-between gap-3">
              <form id="cover-format" phx-change="format">
                <.select
                  id="cover-format-select"
                  name="format"
                  label={gettext("Shown for")}
                  value={@format.uuid}
                  options={Enum.map(@formats, &{format_label(&1, @units), &1.uuid})}
                />
              </form>
              <button
                :if={@can_write}
                id="cover-template"
                type="button"
                phx-click="template"
                disabled={@making}
                class="btn btn-sm"
              >
                <span :if={@making} class="loading loading-spinner loading-xs"></span>
                <.icon :if={!@making} name="hero-squares-2x2" class="w-4 h-4" />
                {gettext("Make a template PDF")}
              </button>
            </div>

            <div
              :if={@drawn}
              id="cover-size"
              class="flex flex-wrap gap-x-6 gap-y-1 text-sm text-base-content/70"
            >
              <span>
                {gettext("Whole cover: %{size} (%{pixels})",
                  size: area(@drawn.geometry.width, @drawn.geometry.height, @units),
                  pixels: pixels(@drawn.geometry.width, @drawn.geometry.height)
                )}
              </span>
              <span :if={@cover["mode"] == "two"}>
                {gettext("Front and back, each: %{size} (%{pixels})",
                  size:
                    area(
                      elem(@drawn.geometry.trim, 0) + @drawn.geometry.bleed,
                      @drawn.geometry.height,
                      @units
                    ),
                  pixels:
                    pixels(
                      elem(@drawn.geometry.trim, 0) + @drawn.geometry.bleed,
                      @drawn.geometry.height
                    )
                )}
              </span>
              <span>
                {ngettext(
                  "Spine: %{width} for %{count} page",
                  "Spine: %{width} for %{count} pages",
                  @drawn.geometry.pages,
                  width: span(@drawn.geometry.spine, @units)
                )}
              </span>
            </div>

            <p
              :if={@drawn && !@drawn.bound && @drawn.pages < @least_pages}
              id="cover-too-thin"
              class="alert alert-warning text-sm"
            >
              {ngettext(
                "A paperback is bound from about %{least} pages; the spine shown is for %{count} page. Name the printer in the format to check its own limit.",
                "A paperback is bound from about %{least} pages; the spine shown is for %{count} pages. Name the printer in the format to check its own limit.",
                @drawn.pages,
                least: @least_pages
              )}
            </p>

            <p
              :if={@drawn && @drawn.bound && @drawn.pages < elem(@drawn.bound, 0)}
              id="cover-too-thin"
              class="alert alert-warning text-sm"
            >
              {ngettext(
                "This format's printer binds a book from %{least} pages; the spine shown is for %{count} page.",
                "This format's printer binds a book from %{least} pages; the spine shown is for %{count} pages.",
                @drawn.pages,
                least: elem(@drawn.bound, 0)
              )}
            </p>

            <p
              :if={
                @drawn && is_integer(@drawn.spine) &&
                  abs(@drawn.spine - @drawn.geometry.spine) > @drawn.geometry.spine_margin
              }
              id="cover-spine-off"
              class="alert alert-warning text-sm"
            >
              {gettext(
                "This image was drawn for a spine of %{have}; the book now needs %{need}.",
                have: span(max(@drawn.spine, 0), @units),
                need: span(@drawn.geometry.spine, @units)
              )}
            </p>

            <div class="rounded-box bg-base-200 p-4">
              <div
                :if={@drawn}
                id="cover-image"
                class={[
                  "mx-auto max-w-4xl bg-white shadow-lg ring-1 ring-black/10 [&>svg]:block [&>svg]:h-auto [&>svg]:w-full",
                  @drawing && "opacity-60"
                ]}
              >
                {Phoenix.HTML.raw(@drawn.svg)}
              </div>
              <div :if={!@drawn} class="flex h-64 items-center justify-center">
                <span :if={@drawing} class="loading loading-spinner"></span>
              </div>
            </div>

            <ul id="cover-legend" class="flex flex-wrap gap-x-5 gap-y-1 text-xs text-base-content/70">
              <li class="flex items-center gap-1.5">
                <svg width="20" height="12" viewBox="0 0 20 12" aria-hidden="true">
                  <line x1="0" y1="6" x2="20" y2="6" stroke="#e6007e" stroke-width="1.5" />
                </svg>
                {gettext("Trim and folds")}
              </li>
              <li class="flex items-center gap-1.5">
                <svg width="20" height="12" viewBox="0 0 20 12" aria-hidden="true">
                  <line
                    x1="0"
                    y1="6"
                    x2="20"
                    y2="6"
                    stroke="#0a84ff"
                    stroke-width="1.5"
                    stroke-dasharray="4 3"
                  />
                </svg>
                {gettext("Text stays inside")}
              </li>
              <li class="flex items-center gap-1.5">
                <svg width="20" height="12" viewBox="0 0 20 12" aria-hidden="true">
                  <rect
                    x="0.5"
                    y="0.5"
                    width="19"
                    height="11"
                    fill="#ffffff"
                    stroke="#3c3c3c"
                    stroke-dasharray="3 2"
                  />
                </svg>
                {gettext("Kept clear for the barcode")}
              </li>
            </ul>
          </div>
        </section>

        <aside id="cover-settings" class="flex w-full shrink-0 flex-col gap-5 xl:w-80">
          <.form
            :if={@can_write}
            for={%{}}
            as={:cover}
            id="cover-form"
            phx-change="change"
            class="flex flex-col gap-4"
          >
            <fieldset class="flex flex-col gap-2">
              <legend class="mb-1 text-sm font-medium">{gettext("Artwork")}</legend>
              <label
                :for={
                  {mode, label} <- [
                    {"two", gettext("Two images: front and back")},
                    {"one", gettext("One image: back, spine and front")}
                  ]
                }
                class="flex items-center gap-2 text-sm"
              >
                <input
                  type="radio"
                  class="radio radio-sm"
                  name="cover[mode]"
                  value={mode}
                  checked={@cover["mode"] == mode}
                />
                {label}
              </label>
            </fieldset>

            <fieldset :if={@cover["mode"] == "two"} class="flex flex-col gap-3">
              <legend class="mb-1 text-sm font-medium">{gettext("Spine")}</legend>
              <label class="flex items-center justify-between gap-3 text-sm">
                {gettext("Colour of the spine and a back without an image")}
                <input
                  id="cover-color"
                  type="color"
                  name="cover[color]"
                  value={@cover["color"]}
                  phx-debounce="300"
                  class="h-8 w-12 cursor-pointer rounded border border-base-300"
                />
              </label>
              <label class="flex items-center gap-2 text-sm">
                <input type="hidden" name="cover[spine_text]" value="false" />
                <input
                  id="cover-spine-text"
                  type="checkbox"
                  class="checkbox checkbox-sm"
                  name="cover[spine_text]"
                  value="true"
                  checked={@cover["spine_text"]}
                />
                {gettext("Title and author on the spine")}
              </label>
              <p
                :if={@drawn && @cover["spine_text"] && !@drawn.geometry.spine_text}
                class="text-xs text-base-content/60"
              >
                {gettext("A spine has text from 79 pages; this book is thinner.")}
              </p>
              <.select
                id="cover-ink"
                name="cover[ink]"
                label={gettext("Spine text")}
                value={@cover["ink"]}
                options={[{gettext("Dark"), "dark"}, {gettext("Light"), "light"}]}
              />
            </fieldset>
          </.form>

          <div :for={slot <- shown_slots(@cover)} id={"cover-slot-#{slot}"} class="flex gap-3">
            <div class="flex h-24 w-16 shrink-0 items-center justify-center overflow-hidden rounded border border-dashed border-base-300 bg-base-200">
              <img
                :if={@thumbs[slot]}
                src={@thumbs[slot].thumb}
                alt=""
                class="h-full w-full object-cover"
              />
              <.icon :if={!@thumbs[slot]} name="hero-photo" class="h-6 w-6 text-base-content/40" />
            </div>
            <div class="flex min-w-0 flex-1 flex-col gap-1">
              <span class="text-sm font-medium">{slot_label(slot)}</span>
              <span :if={@thumbs[slot]} class="truncate text-xs text-base-content/60">
                {@thumbs[slot].name}
              </span>
              <span
                :if={@drawn && @drawn.resolutions[slot]}
                data-resolution={slot}
                class={[
                  "text-xs",
                  if(@drawn.resolutions[slot] < @ppi,
                    do: "text-warning",
                    else: "text-base-content/60"
                  )
                ]}
              >
                {gettext("%{have} pixels to the inch as printed; %{need} are needed",
                  have: @drawn.resolutions[slot],
                  need: @ppi
                )}
              </span>
              <div :if={@can_write} class="mt-1 flex flex-wrap gap-1">
                <button
                  type="button"
                  phx-click="pick"
                  phx-value-slot={slot}
                  class="btn btn-xs"
                >
                  {if @thumbs[slot], do: gettext("Replace"), else: gettext("Choose an image")}
                </button>
                <button
                  :if={@cover[slot]}
                  type="button"
                  phx-click="clear"
                  phx-value-slot={slot}
                  class="btn btn-ghost btn-xs"
                >
                  {gettext("Remove")}
                </button>
              </div>
            </div>
          </div>
        </aside>
      </div>

      <.modal
        :if={@picking && @can_write && @library}
        id="cover-picker-modal"
        show
        on_close="close"
        max_width="7xl"
        max_height="85vh"
      >
        <:title>{slot_label(@picking)}</:title>
        <.live_component
          module={MediaBrowser}
          id={@picker}
          picker
          pick_mode={:single}
          only_file_type="image"
          library_uuid={@library.uuid}
          removal_guard={PhoenixKitBooks.Galleries.RemovalGuard}
          phoenix_kit_current_user={assigns[:phoenix_kit_current_user]}
          phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
          parent_uploads={@uploads}
        />
      </.modal>
    </div>
    """
  end
end
