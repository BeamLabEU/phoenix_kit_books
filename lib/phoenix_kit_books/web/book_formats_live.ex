defmodule PhoenixKitBooks.Web.BookFormatsLive do
  @moduledoc """
  A book's formats (`/admin/books/:uuid/formats`): the unit system its
  lengths are shown in, and the outputs it is made in, each with its own
  settings. Every member sees them; the owner changes them.

  The form in the dialog is kept as the text the browser sent, so a value
  that was refused stays as it was typed, and a section that is switched off
  (margins, a custom page size) is simply not in the form: `Formats` keeps
  what the format had for a field it was not sent.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  import PhoenixKitBooks.Web.BookHeader

  alias PhoenixKitBooks.{
    Books,
    Chapters,
    Editions,
    Errors,
    Events,
    Formats,
    Paths,
    Preflight,
    Units
  }

  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.{Activity, BookForm}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Formats"),
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       book: nil,
       chapters: [],
       formats: [],
       units: "metric",
       editing: nil,
       editions: %{},
       generating: nil,
       checking: nil,
       reports: %{},
       can_write: false,
       subscribed: nil
     )}
  end

  @impl true
  def handle_async(:generate, {:ok, {:ok, edition}}, socket) do
    book = socket.assigns.book

    Activity.log(socket, "format.generated", "format", edition.format_uuid, %{
      book_uuid: book.uuid,
      file_uuid: edition.file_uuid
    })

    {:noreply,
     socket
     |> assign(generating: nil, editions: editions(scope(socket), book))
     |> put_flash(:info, gettext("The PDF was generated and kept in the book's media."))
     |> check_generated(edition.format_uuid)}
  end

  def handle_async(:generate, {:ok, {:error, reason}}, socket) do
    {:noreply, socket |> assign(generating: nil) |> put_flash(:error, Errors.message(reason))}
  end

  def handle_async(:generate, {:exit, _reason}, socket) do
    {:noreply,
     socket |> assign(generating: nil) |> put_flash(:error, Errors.message(:edition_storage))}
  end

  def handle_async({:check, uuid}, {:ok, {:ok, report}}, socket) do
    {:noreply,
     assign(socket, checking: nil, reports: Map.put(socket.assigns.reports, uuid, report))}
  end

  # The check a generated file started says aloud what it found; one that
  # could not be made is left unsaid, the file being there all the same.
  def handle_async({:check_generated, uuid}, {:ok, {:ok, report}}, socket) do
    socket =
      assign(socket, checking: nil, reports: Map.put(socket.assigns.reports, uuid, report))

    if Enum.any?(report.findings, &(&1.level == :error)) do
      {:noreply,
       put_flash(
         socket,
         :error,
         gettext("The file was generated, but its printer would refuse it: see the check below.")
       )}
    else
      {:noreply, socket}
    end
  end

  def handle_async({:check_generated, _uuid}, _result, socket),
    do: {:noreply, assign(socket, checking: nil)}

  def handle_async({:check, _uuid}, {:ok, {:error, reason}}, socket) do
    {:noreply, socket |> assign(checking: nil) |> put_flash(:error, Errors.message(reason))}
  end

  def handle_async({:check, _uuid}, {:exit, _reason}, socket) do
    {:noreply,
     socket |> assign(checking: nil) |> put_flash(:error, Errors.message({:typeset, ""}))}
  end

  @impl true
  def handle_params(%{"uuid" => uuid}, _uri, socket), do: {:noreply, load(socket, uuid)}

  @impl true
  def handle_info({event, payload}, socket)
      when event in [:books_chapter_saved, :books_book_changed] do
    if Events.own?(payload) or is_nil(socket.assigns.book) do
      {:noreply, socket}
    else
      units = socket.assigns.units
      socket = load(socket, socket.assigns.book.uuid)

      # The open dialog's numbers were typed in the previous system. Parsing
      # them with the new one would store a different length.
      socket =
        cond do
          socket.assigns.editing && socket.assigns.units != units ->
            socket
            |> assign(:editing, nil)
            |> put_flash(:info, gettext("The unit system changed, so this form was closed."))

          socket.assigns.editing && socket.assigns.editing.uuid &&
              not Enum.any?(socket.assigns.formats, &(&1.uuid == socket.assigns.editing.uuid)) ->
            assign(socket, :editing, nil)

          true ->
            socket
        end

      {:noreply, socket}
    end
  end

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

        assign(socket,
          book: book,
          chapters: Chapters.list_chapters(book),
          formats: Formats.list(book),
          units: Formats.units(book),
          can_manage: Books.can?(book.role, :manage),
          can_write: Books.can?(book.role, :write),
          editions: editions(scope(socket), book),
          subscribed: subscribed,
          page_crumbs: [
            %{
              label: Book.title_in(book, BookForm.viewing_language()),
              path: Paths.book(book.uuid)
            }
          ]
        )

      {:error, _} ->
        socket
        |> put_flash(:error, Errors.message(:not_found))
        |> push_navigate(to: Paths.index())
    end
  end

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  # The book's generated files by the format they were made for.
  # A file made for a printer is checked as soon as it exists, so a file the
  # printer would refuse is not uploaded because Check was never pressed.
  defp check_generated(%{assigns: %{checking: nil}} = socket, uuid) do
    %{book: book, formats: formats} = socket.assigns

    case Enum.find(formats, &(&1.uuid == uuid and printer?(&1))) do
      nil ->
        socket

      format ->
        socket
        |> assign(checking: uuid)
        |> start_async({:check_generated, uuid}, fn -> Preflight.check(book, format) end)
    end
  end

  defp check_generated(socket, _uuid), do: socket

  defp printer?(%{kind: "pdf"} = format), do: Formats.settings(format)["printer"] != "none"
  defp printer?(_format), do: false

  defp editions(scope, book), do: scope |> Editions.list(book) |> Enum.group_by(& &1.format_uuid)

  # ── Events ─────────────────────────────────────────────────────────

  @impl true
  def handle_event("units", %{"units" => system}, socket) do
    case Formats.set_units(scope(socket), socket.assigns.book, system) do
      {:ok, book} ->
        Activity.log(socket, "book.units_changed", "book", book.uuid, %{units: system})
        Events.book_changed(book.uuid)
        {:noreply, socket |> assign(:editing, nil) |> load(book.uuid)}

      {:error, reason} ->
        {:noreply, failed(socket, reason)}
    end
  end

  def handle_event("add", %{"kind" => kind}, %{assigns: %{can_manage: true}} = socket) do
    if kind in Formats.kinds() do
      values =
        Formats.form(kind, Formats.defaults(kind, socket.assigns.units), socket.assigns.units)

      {:noreply, assign(socket, :editing, editing(kind, nil, Map.put(values, "name", "")))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("edit", %{"id" => id}, %{assigns: %{can_manage: true}} = socket) do
    case Formats.fetch(socket.assigns.book, id) do
      {:ok, format} ->
        values = Formats.form(format.kind, Formats.settings(format), socket.assigns.units)

        {:noreply,
         assign(
           socket,
           :editing,
           editing(format.kind, format.uuid, Map.put(values, "name", format.name))
         )}

      {:error, reason} ->
        {:noreply, failed(socket, reason)}
    end
  end

  def handle_event("change", %{"format" => params}, %{assigns: %{editing: %{}}} = socket)
      when is_map(params) do
    {:noreply, update(socket, :editing, &changed(&1, params, socket.assigns.units))}
  end

  def handle_event("save", %{"format" => params}, %{assigns: %{editing: %{} = editing}} = socket)
      when is_map(params) do
    %{book: book} = socket.assigns
    editing = changed(editing, params, socket.assigns.units)

    result =
      if editing.uuid,
        do: Formats.update(scope(socket), book, editing.uuid, params),
        else: Formats.create(scope(socket), book, editing.kind, params)

    case result do
      {:ok, format} ->
        action = if editing.uuid, do: "format.updated", else: "format.created"

        Activity.log(socket, action, "format", format.uuid, %{
          book_uuid: book.uuid,
          kind: format.kind
        })

        Events.book_changed(book.uuid)

        {:noreply,
         socket
         |> assign(editing: nil, reports: Map.delete(socket.assigns.reports, format.uuid))
         |> load(book.uuid)}

      {:error, {:format_fields, bad}} ->
        {:noreply, assign(socket, :editing, %{editing | bad: bad})}

      {:error, reason} ->
        {:noreply, failed(socket, reason)}
    end
  end

  def handle_event("generate", %{"id" => id}, %{assigns: %{generating: nil}} = socket) do
    %{book: book, formats: formats} = socket.assigns
    scope = scope(socket)

    case Enum.find(formats, &(&1.uuid == id)) do
      nil ->
        {:noreply, socket}

      format ->
        {:noreply,
         socket
         |> assign(generating: format.uuid)
         |> start_async(:generate, fn -> Editions.generate(scope, book, format) end)}
    end
  end

  # A check reads the book as it stands: anyone who may open it may ask.
  def handle_event("check", %{"id" => id}, %{assigns: %{checking: nil}} = socket) do
    %{book: book, formats: formats} = socket.assigns

    case Enum.find(formats, &(&1.uuid == id and &1.kind == "pdf")) do
      nil ->
        {:noreply, socket}

      format ->
        {:noreply,
         socket
         |> assign(checking: format.uuid)
         |> start_async({:check, format.uuid}, fn -> Preflight.check(book, format) end)}
    end
  end

  def handle_event("cover", %{"id" => id}, %{assigns: %{generating: nil}} = socket) do
    %{book: book, formats: formats} = socket.assigns
    scope = scope(socket)

    case Enum.find(formats, &(&1.uuid == id and &1.kind == "pdf")) do
      nil ->
        {:noreply, socket}

      format ->
        {:noreply,
         socket
         |> assign(generating: format.uuid <> ":cover")
         |> start_async(:generate, fn -> Editions.generate_cover(scope, book, format) end)}
    end
  end

  def handle_event("delete", %{"id" => id}, socket) do
    %{book: book} = socket.assigns

    case Formats.delete(scope(socket), book, id) do
      {:ok, format} ->
        Activity.log(socket, "format.deleted", "format", format.uuid, %{
          book_uuid: book.uuid,
          kind: format.kind
        })

        Events.book_changed(book.uuid)

        socket =
          if socket.assigns.editing && socket.assigns.editing.uuid == format.uuid,
            do: assign(socket, :editing, nil),
            else: socket

        {:noreply, load(socket, book.uuid)}

      {:error, reason} ->
        {:noreply, failed(socket, reason)}
    end
  end

  def handle_event("close", _params, socket), do: {:noreply, assign(socket, :editing, nil)}
  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp failed(socket, reason) do
    socket
    |> assign(:editing, nil)
    |> put_flash(:error, Errors.message(reason))
    |> load(socket.assigns.book.uuid)
  end

  defp editing(kind, uuid, values), do: %{kind: kind, uuid: uuid, values: values, bad: []}

  # Custom starts from the page the format already had, turned, so the
  # fields labelled Width and Height are that page. Changing orientation
  # swaps the two sides; a named size is turned later, from the size table.
  defp changed(editing, params, units) do
    params = Map.take(params, Map.keys(editing.values))
    values = Map.merge(editing.values, params)
    %{editing | values: adjust_page(editing, values, units), bad: []}
  end

  defp adjust_page(%{kind: "pdf", values: previous}, values, units) do
    values =
      if values["size"] == "custom" and previous["size"] != "custom" do
        {width, height} =
          Formats.page_size(%{
            "size" => previous["size"],
            "orientation" => previous["orientation"]
          })

        Map.merge(values, %{
          "width" => Units.show(width, units),
          "height" => Units.show(height, units)
        })
      else
        values
      end

    if values["size"] == "custom" and values["orientation"] != previous["orientation"] do
      Map.merge(values, %{"width" => values["height"], "height" => values["width"]})
    else
      values
    end
  end

  defp adjust_page(_editing, values, _units), do: values

  # ── Words ──────────────────────────────────────────────────────────

  defp kind_label("pdf"), do: gettext("PDF")
  defp kind_label("epub"), do: gettext("EPUB")
  defp kind_label("web"), do: gettext("Web edition")

  defp kind_icon("pdf"), do: "hero-document"
  defp kind_icon("epub"), do: "hero-book-open"
  defp kind_icon("web"), do: "hero-globe-alt"

  defp size_label("a4"), do: "A4"
  defp size_label("a5"), do: "A5"
  defp size_label("a6"), do: "A6"
  defp size_label("b5"), do: "B5"
  defp size_label("letter"), do: gettext("US Letter")
  defp size_label("legal"), do: gettext("US Legal")
  defp size_label("half_letter"), do: gettext("Half Letter")
  defp size_label("trade"), do: gettext("US Trade")
  defp size_label("pocket"), do: gettext("Pocket")
  defp size_label("custom"), do: gettext("Custom")

  defp dimensions({width, height}, units),
    do: "#{Units.show(width, units)} × #{Units.show(height, units)} #{Units.abbreviation(units)}"

  defp size_options(units) do
    Enum.map(Formats.sizes(), fn {key, size} ->
      {"#{size_label(key)} (#{dimensions(size, units)})", key}
    end) ++ [{size_label("custom"), "custom"}]
  end

  defp units_label("metric"), do: gettext("Metric (millimetres)")
  defp units_label("us"), do: gettext("US (inches)")

  defp choice_label("printer", "none"), do: gettext("None")
  defp choice_label("printer", "kdp"), do: gettext("Amazon KDP paperback")
  defp choice_label("paper", "white"), do: gettext("Black ink, white paper")
  defp choice_label("paper", "cream"), do: gettext("Black ink, cream paper")
  defp choice_label("paper", "color"), do: gettext("Standard colour")
  defp choice_label("paper", "color_premium"), do: gettext("Premium colour")
  defp choice_label("toc_depth", "1"), do: gettext("Chapters only")
  defp choice_label("toc_depth", "2"), do: gettext("Chapters and sections")
  defp choice_label("toc_depth", "3"), do: gettext("Three levels of headings")
  defp choice_label("images", "original"), do: gettext("Original size")

  defp choice_label("images", size),
    do: gettext("At most %{size} px on the long side", size: size)

  defp choice_label("align", "justify"), do: gettext("Justified")
  defp choice_label("align", "left"), do: gettext("Aligned left")
  defp choice_label("pages", "chapter"), do: gettext("One page per chapter")
  defp choice_label("pages", "single"), do: gettext("The whole book on one page")
  defp choice_label("width", "narrow"), do: gettext("Narrow")
  defp choice_label("width", "medium"), do: gettext("Medium")
  defp choice_label("width", "wide"), do: gettext("Wide")
  defp choice_label("theme", "auto"), do: gettext("The reader's device decides")
  defp choice_label("theme", "light"), do: gettext("Light")
  defp choice_label("theme", "dark"), do: gettext("Dark")

  defp option_label("toc_depth"), do: gettext("Table of contents")
  defp option_label("images"), do: gettext("Image size")
  defp option_label("align"), do: gettext("Text alignment")
  defp option_label("pages"), do: gettext("Pages")
  defp option_label("width"), do: gettext("Text column")
  defp option_label("theme"), do: gettext("Colours")
  defp option_label("embed_fonts"), do: gettext("Embed the book's fonts")
  defp option_label("hyphenate"), do: gettext("Hyphenate words")
  defp option_label("reader_controls"), do: gettext("Let the reader change text size and colours")
  defp option_label("interactive"), do: gettext("Show interactive media")

  defp options(kind, option),
    do: Enum.map(Formats.choices(kind, option), &{choice_label(option, &1), &1})

  # ── A check's findings, in words ───────────────────────────────────

  defp finding(%{check: :trim, side: side} = f, units) do
    range = "#{Units.show(f.min, units)}–#{Units.show(f.max, units)} #{Units.abbreviation(units)}"

    case side do
      :width -> gettext("The page's width must be %{range}.", range: range)
      :height -> gettext("The page's height must be %{range}.", range: range)
    end
  end

  defp finding(%{check: :pages_few} = f, _units),
    do:
      gettext("The book has %{have} pages; this paper takes %{need} at least.",
        have: f.have,
        need: f.need
      )

  defp finding(%{check: :pages_many} = f, _units),
    do:
      gettext("The book has %{have} pages; this paper and page size take %{need} at most.",
        have: f.have,
        need: f.need
      )

  defp finding(%{check: :no_margins}, _units),
    do: gettext("The format has no margins; a printed page needs them.")

  defp finding(%{check: :not_facing}, _units),
    do:
      gettext(
        "The pages do not face, so the wider margin is not at the spine on left-hand pages."
      )

  defp finding(%{check: :margin, edge: :inside} = f, units),
    do:
      gettext(
        "The inner margin is %{have}; a book of %{pages} pages needs %{need} at least.",
        have: span(f.have, units),
        need: span(f.need, units),
        pages: f.pages
      )

  defp finding(%{check: :margin, edge: edge} = f, units) do
    have = span(f.have, units)
    need = span(f.need, units)

    case edge do
      :outside ->
        gettext("The outer margin is %{have}; it must be %{need} at least.",
          have: have,
          need: need
        )

      :top ->
        gettext("The top margin is %{have}; it must be %{need} at least.", have: have, need: need)

      :bottom ->
        gettext("The bottom margin is %{have}; it must be %{need} at least.",
          have: have,
          need: need
        )
    end
  end

  defp finding(%{check: :bleed_inside}, _units),
    do: gettext("The bleed at the inner edge must be none.")

  defp finding(%{check: :bleed, edge: edge} = f, units) do
    have = span(f.have, units)
    need = span(f.need, units)

    case edge do
      :outside ->
        gettext("The outer bleed is %{have}; it must be %{need}.", have: have, need: need)

      :top ->
        gettext("The top bleed is %{have}; it must be %{need}.", have: have, need: need)

      :bottom ->
        gettext("The bottom bleed is %{have}; it must be %{need}.", have: have, need: need)
    end
  end

  defp finding(%{check: :full_page_without_bleed} = f, units),
    do:
      gettext(
        "A gallery fills its pages, but the format has no bleed: a white strip may show at the edge. Set a bleed of %{need} at the top, the bottom and the outer edge.",
        need: span(f.need, units)
      )

  defp finding(%{check: :not_print}, _units),
    do:
      gettext(
        "The format is not made for a printer: the file has bookmarks and links, and may have transparency."
      )

  defp finding(%{check: :images_missing, count: count}, _units),
    do:
      ngettext(
        "%{count} image cannot be read and prints as a grey box.",
        "%{count} images cannot be read and print as grey boxes.",
        count,
        count: count
      )

  defp finding(%{check: :image} = f, _units),
    do:
      gettext(
        "An image on page %{page} has %{have} pixels to the inch at the size it is printed; %{need} are needed.",
        page: f.page,
        have: f.have,
        need: f.need
      )

  defp finding(%{check: :text, what: what} = f, _units) do
    have = f.have
    need = trunc(f.need)

    case what do
      :header ->
        gettext(
          "Running headers are set at %{have} pt; text smaller than %{need} pt may not print clearly.",
          have: have,
          need: need
        )

      :footer ->
        gettext(
          "Running footers are set at %{have} pt; text smaller than %{need} pt may not print clearly.",
          have: have,
          need: need
        )

      :footnote ->
        gettext(
          "Footnotes are set at %{have} pt; text smaller than %{need} pt may not print clearly.",
          have: have,
          need: need
        )

      :caption ->
        gettext(
          "Captions and credits are set at %{have} pt; text smaller than %{need} pt may not print clearly.",
          have: have,
          need: need
        )
    end
  end

  defp finding(%{check: :cover_unset}, _units),
    do: gettext("The cover has no artwork yet. Choose its images on the Cover tab.")

  defp finding(%{check: :cover_image, slot: slot} = f, _units) do
    case slot do
      "front" ->
        gettext(
          "The front cover's image has %{have} pixels to the inch at the size it is printed; %{need} are needed.",
          have: f.have,
          need: f.need
        )

      "back" ->
        gettext(
          "The back cover's image has %{have} pixels to the inch at the size it is printed; %{need} are needed.",
          have: f.have,
          need: f.need
        )

      _ ->
        gettext(
          "The cover's image has %{have} pixels to the inch at the size it is printed; %{need} are needed.",
          have: f.have,
          need: f.need
        )
    end
  end

  defp finding(%{check: :cover_spine} = f, units),
    do:
      gettext(
        "The cover's image was drawn for a spine of %{have}; a book of %{pages} pages needs %{need}.",
        have: span(f.have, units),
        need: span(f.need, units),
        pages: f.pages
      )

  defp span(micrometres, units),
    do: "#{Units.show(micrometres, units)} #{Units.abbreviation(units)}"

  defp edge_label("inside", true), do: gettext("Inner")
  defp edge_label("outside", true), do: gettext("Outer")
  defp edge_label("inside", false), do: gettext("Left")
  defp edge_label("outside", false), do: gettext("Right")
  defp edge_label("top", _facing), do: gettext("Top")
  defp edge_label("bottom", _facing), do: gettext("Bottom")

  defp title(%{name: name}) when name != "", do: name
  defp title(%{kind: "pdf"} = format), do: size_label(Formats.settings(format)["size"])
  defp title(%{kind: kind}), do: kind_label(kind)

  # One line saying what the format is set to.
  defp summary(%{kind: "pdf"} = format, units) do
    settings = Formats.settings(format)
    facing = settings["facing"]

    edges = fn group ->
      Enum.map_join(~w(inside outside top bottom), " · ", fn edge ->
        "#{edge_label(edge, facing)} #{Units.show(settings["#{group}_#{edge}"], units)}"
      end)
    end

    bleed? = Enum.any?(~w(inside outside top bottom), &(settings["bleed_#{&1}"] > 0))

    {width, height} = page_size = Formats.page_size(settings)

    orientation =
      cond do
        width > height -> gettext("Landscape")
        width < height -> gettext("Portrait")
        true -> nil
      end

    [
      dimensions(page_size, units),
      orientation,
      if(facing, do: gettext("Facing pages"), else: gettext("Single pages")),
      if(settings["margins"],
        do:
          gettext("Margins: %{edges} %{unit}",
            edges: edges.("margin"),
            unit: Units.abbreviation(units)
          ),
        else: gettext("No margins")
      ),
      bleed? &&
        gettext("Bleed: %{edges} %{unit}",
          edges: edges.("bleed"),
          unit: Units.abbreviation(units)
        ),
      settings["print"] && gettext("For a printer"),
      settings["printer"] != "none" &&
        "#{choice_label("printer", settings["printer"])}: #{choice_label("paper", settings["paper"])}"
    ]
    |> Enum.filter(& &1)
  end

  defp summary(%{kind: kind} = format, _units) do
    settings = Formats.settings(format)

    choices =
      for {option, _} <- options_of(kind, :choices),
          do: "#{option_label(option)}: #{choice_label(option, settings[option])}"

    switches =
      for {option, _} <- options_of(kind, :switches), settings[option], do: option_label(option)

    choices ++ switches
  end

  # A kind's options in the order its form shows them.
  defp options_of("epub", :choices), do: [{"toc_depth", nil}, {"images", nil}, {"align", nil}]
  defp options_of("web", :choices), do: [{"pages", nil}, {"width", nil}, {"theme", nil}]
  defp options_of("epub", :switches), do: [{"embed_fonts", nil}, {"hyphenate", nil}]
  defp options_of("web", :switches), do: [{"reader_controls", nil}, {"interactive", nil}]

  defp errors(editing, key),
    do: if(key in editing.bad, do: [gettext("Check this value.")], else: [])

  # ── Page ───────────────────────────────────────────────────────────

  attr(:editing, :map, required: true)
  attr(:key, :string, required: true)
  attr(:label, :string, required: true)

  defp switch(assigns) do
    ~H"""
    <label class="flex items-center gap-2">
      <input type="hidden" name={"format[#{@key}]"} value="false" />
      <input
        id={"format-#{@key}"}
        class="checkbox checkbox-sm"
        type="checkbox"
        name={"format[#{@key}]"}
        value="true"
        checked={@editing.values[@key] == "true"}
      />
      {@label}
    </label>
    """
  end

  attr(:editing, :map, required: true)
  attr(:group, :string, required: true)
  attr(:units, :string, required: true)

  defp edges(assigns) do
    ~H"""
    <div class="grid grid-cols-2 gap-2 sm:grid-cols-4">
      <.input
        :for={edge <- ~w(inside outside top bottom)}
        type="text"
        inputmode="decimal"
        id={"format-#{@group}-#{edge}"}
        name={"format[#{@group}_#{edge}]"}
        label={"#{edge_label(edge, @editing.values["facing"] == "true")} (#{Units.abbreviation(@units)})"}
        value={@editing.values["#{@group}_#{edge}"]}
        errors={errors(@editing, "#{@group}_#{edge}")}
      />
    </div>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@book} class="flex flex-col px-4 py-6 gap-6">
      <.book_header book={@book} chapters={@chapters} active={:formats} />

      <div class="flex flex-wrap items-end justify-between gap-3">
        <form id="book-units" phx-change="units">
          <.select
            id="book-units-select"
            name="units"
            label={gettext("Document units")}
            value={@units}
            options={Enum.map(Units.systems(), &{units_label(&1), &1})}
            disabled={!@can_manage}
          />
        </form>
        <div :if={@can_manage} id="add-format" class="flex flex-wrap gap-2">
          <button
            :for={kind <- Formats.kinds()}
            type="button"
            phx-click="add"
            phx-value-kind={kind}
            disabled={kind != "pdf" and Enum.any?(@formats, &(&1.kind == kind))}
            class="btn btn-sm"
          >
            <.icon name="hero-plus" class="w-4 h-4" /> {kind_label(kind)}
          </button>
        </div>
      </div>

      <.empty_state
        :if={@formats == []}
        icon="hero-rectangle-stack"
        title={gettext("This book has no formats yet")}
        description={
          gettext("Add a PDF for each page size the book is made in, and an EPUB or a web edition.")
        }
      />

      <ul :if={@formats != []} id="formats" class="flex flex-col gap-3">
        <li
          :for={format <- @formats}
          id={"format-#{format.uuid}"}
          class="flex flex-wrap items-start gap-3 rounded-box border border-base-300 p-4"
        >
          <.icon name={kind_icon(format.kind)} class="mt-1 w-5 h-5 text-base-content/60" />
          <div class="min-w-0 flex-1">
            <div class="flex flex-wrap items-center gap-2">
              <strong>{title(format)}</strong>
              <span class="badge badge-ghost badge-sm">{kind_label(format.kind)}</span>
            </div>
            <p class="mt-1 text-sm text-base-content/70">
              {Enum.join(summary(format, @units), " · ")}
            </p>
          </div>
          <div class="flex gap-1">
            <button
              :if={format.kind == "pdf" && Formats.settings(format)["printer"] != "none"}
              id={"check-#{format.uuid}"}
              type="button"
              phx-click="check"
              phx-value-id={format.uuid}
              disabled={@checking != nil}
              class="btn btn-sm"
            >
              <span :if={@checking == format.uuid} class="loading loading-spinner loading-xs"></span>
              <.icon
                :if={@checking != format.uuid}
                name="hero-clipboard-document-check"
                class="w-4 h-4"
              />
              {gettext("Check")}
            </button>
            <button
              :if={@can_write && format.kind == "pdf"}
              id={"generate-#{format.uuid}"}
              type="button"
              phx-click="generate"
              phx-value-id={format.uuid}
              disabled={@generating != nil}
              class="btn btn-sm"
            >
              <span :if={@generating == format.uuid} class="loading loading-spinner loading-xs"></span>
              <.icon :if={@generating != format.uuid} name="hero-document-arrow-down" class="w-4 h-4" />
              {gettext("Generate PDF")}
            </button>
            <button
              :if={@can_write && format.kind == "pdf"}
              id={"cover-#{format.uuid}"}
              type="button"
              phx-click="cover"
              phx-value-id={format.uuid}
              disabled={@generating != nil}
              class="btn btn-sm"
            >
              <span
                :if={@generating == format.uuid <> ":cover"}
                class="loading loading-spinner loading-xs"
              ></span>
              <.icon
                :if={@generating != format.uuid <> ":cover"}
                name="hero-photo"
                class="w-4 h-4"
              />
              {gettext("Generate cover")}
            </button>
            <button
              :if={@can_manage}
              type="button"
              phx-click="edit"
              phx-value-id={format.uuid}
              class="btn btn-ghost btn-sm"
            >
              <.icon name="hero-pencil" class="w-4 h-4" /> {gettext("Edit")}
            </button>
            <button
              :if={@can_manage}
              type="button"
              phx-click="delete"
              phx-value-id={format.uuid}
              data-confirm={gettext("Remove this format from the book?")}
              class="btn btn-ghost btn-sm"
              aria-label={gettext("Remove")}
              title={gettext("Remove")}
            >
              <.icon name="hero-trash" class="w-4 h-4" />
            </button>
          </div>
          <div
            :if={report = @reports[format.uuid]}
            id={"report-#{format.uuid}"}
            class="w-full border-t border-base-300 pt-3 text-sm"
          >
            <p class="font-medium">
              {choice_label("printer", report.printer)} · {ngettext(
                "%{count} page",
                "%{count} pages",
                report.pages,
                count: report.pages
              )}
            </p>
            <p :if={report.findings == []} class="mt-1 flex items-center gap-2 text-success">
              <.icon name="hero-check-circle" class="w-4 h-4" />
              {gettext("Nothing found that the printer would refuse.")}
            </p>
            <ul :if={report.findings != []} class="mt-1 flex flex-col gap-1">
              <li
                :for={found <- report.findings}
                data-level={found.level}
                data-check={found.check}
                class="flex items-start gap-2"
              >
                <.icon
                  name={
                    if found.level == :error,
                      do: "hero-x-circle",
                      else: "hero-exclamation-triangle"
                  }
                  class={"mt-0.5 w-4 h-4 shrink-0 " <> if(found.level == :error, do: "text-error", else: "text-warning")}
                />
                <span>{finding(found, @units)}</span>
              </li>
            </ul>
          </div>
          <ul
            :if={Map.get(@editions, format.uuid, []) != []}
            id={"editions-#{format.uuid}"}
            class="flex w-full flex-col divide-y divide-base-300 border-t border-base-300 pt-1 text-sm"
          >
            <li
              :for={edition <- Map.get(@editions, format.uuid, [])}
              id={"edition-#{edition.file_uuid}"}
              class="flex flex-wrap items-center gap-x-3 gap-y-1 py-2"
            >
              <.icon name="hero-document" class="w-4 h-4 text-base-content/60" />
              <span class="min-w-0 flex-1 truncate">{edition.name}</span>
              <span :if={edition.part == "cover"} class="badge badge-ghost badge-sm">
                {gettext("Cover")}
              </span>
              <span :if={edition.part == "template"} class="badge badge-ghost badge-sm">
                {gettext("Cover template")}
              </span>
              <span
                :if={is_integer(edition.pages) && edition.part == "book"}
                class="text-base-content/70"
              >
                {ngettext("%{count} page", "%{count} pages", edition.pages, count: edition.pages)}
              </span>
              <span
                :if={is_integer(edition.pages) && edition.part != "book"}
                class="text-base-content/70"
              >
                {ngettext(
                  "for a book of %{count} page",
                  "for a book of %{count} pages",
                  edition.pages,
                  count: edition.pages
                )}
              </span>
              <.file_size :if={edition.size} bytes={edition.size} class="text-base-content/70" />
              <a
                href={edition.open_url}
                target="_blank"
                rel="noopener"
                data-edition-open
                class="btn btn-ghost btn-xs"
              >
                <.icon name="hero-arrow-top-right-on-square" class="w-4 h-4" /> {gettext("Open")}
              </a>
              <a href={edition.url} download={edition.name} class="btn btn-ghost btn-xs">
                <.icon name="hero-arrow-down-tray" class="w-4 h-4" /> {gettext("Download")}
              </a>
            </li>
          </ul>
        </li>
      </ul>

      <.modal
        :if={@can_manage && @editing}
        id="format-modal"
        show
        on_close="close"
        max_width="2xl"
      >
        <:title>
          {if @editing.uuid,
            do: kind_label(@editing.kind),
            else: gettext("New format: %{kind}", kind: kind_label(@editing.kind))}
        </:title>
        <.form
          for={%{}}
          as={:format}
          id="format-form"
          phx-change="change"
          phx-submit="save"
          class="mt-3 grid gap-3"
        >
          <.input
            type="text"
            id="format-name"
            name="format[name]"
            label={gettext("Name (optional)")}
            value={@editing.values["name"]}
            maxlength="80"
            errors={errors(@editing, "name")}
          />

          <%= if @editing.kind == "pdf" do %>
            <div class="grid gap-3 sm:grid-cols-2">
              <.select
                id="format-size"
                name="format[size]"
                label={gettext("Page size")}
                value={@editing.values["size"]}
                options={size_options(@units)}
              />
              <.select
                id="format-orientation"
                name="format[orientation]"
                label={gettext("Orientation")}
                value={@editing.values["orientation"]}
                options={[{gettext("Portrait"), "portrait"}, {gettext("Landscape"), "landscape"}]}
              />
            </div>
            <div :if={@editing.values["size"] == "custom"} class="grid grid-cols-2 gap-3">
              <.input
                :for={{key, label} <- [{"width", gettext("Width")}, {"height", gettext("Height")}]}
                type="text"
                inputmode="decimal"
                id={"format-#{key}"}
                name={"format[#{key}]"}
                label={"#{label} (#{Units.abbreviation(@units)})"}
                value={@editing.values[key]}
                errors={errors(@editing, key)}
              />
            </div>
            <.switch editing={@editing} key="facing" label={gettext("Facing pages")} />
            <.switch editing={@editing} key="margins" label={gettext("Margins")} />
            <.edges
              :if={@editing.values["margins"] == "true"}
              editing={@editing}
              group="margin"
              units={@units}
            />
            <span class="text-sm font-medium">{gettext("Bleed")}</span>
            <.edges editing={@editing} group="bleed" units={@units} />
            <.switch editing={@editing} key="print" label={gettext("For a printer")} />
            <p class="text-xs text-base-content/60">
              {gettext("The file is made without bookmarks, links and transparency.")}
            </p>
            <div class="grid gap-3 sm:grid-cols-2">
              <.select
                id="format-printer"
                name="format[printer]"
                label={gettext("Checked for")}
                value={@editing.values["printer"]}
                options={options("pdf", "printer")}
              />
              <.select
                :if={@editing.values["printer"] != "none"}
                id="format-paper"
                name="format[paper]"
                label={gettext("Ink and paper")}
                value={@editing.values["paper"]}
                options={options("pdf", "paper")}
              />
            </div>
          <% else %>
            <.select
              :for={{option, _} <- options_of(@editing.kind, :choices)}
              id={"format-#{option}"}
              name={"format[#{option}]"}
              label={option_label(option)}
              value={@editing.values[option]}
              options={options(@editing.kind, option)}
            />
            <.switch
              :for={{option, _} <- options_of(@editing.kind, :switches)}
              editing={@editing}
              key={option}
              label={option_label(option)}
            />
          <% end %>

          <div class="mt-2 flex gap-2">
            <button id="format-save" type="submit" class="btn btn-primary btn-sm">
              {if @editing.uuid, do: gettext("Save"), else: gettext("Add format")}
            </button>
            <button type="button" phx-click="close" class="btn btn-sm">{gettext("Cancel")}</button>
          </div>
        </.form>
      </.modal>
    </div>
    """
  end
end
