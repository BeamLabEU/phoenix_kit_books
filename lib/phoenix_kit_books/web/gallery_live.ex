defmodule PhoenixKitBooks.Web.GalleryLive do
  @moduledoc "The paginated gallery preview and its image and layout controls."
  use PhoenixKitWeb, :live_view
  use PhoenixKitWeb.Components.MediaBrowser.Embed
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKitBooks.{Books, Chapters, Errors, Events, Galleries, Paths}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.{Activity, BookForm}
  alias PhoenixKitWeb.Components.Core.PhotoGallery
  alias PhoenixKitWeb.Components.MediaBrowser

  # The picker's component id: its messages to this page carry it.
  @picker "gallery-picker"

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       chapter: nil,
       editing: nil,
       picking: false,
       library: nil,
       uploading: false,
       error: nil,
       generation: 0,
       subscribed: nil,
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       page_title: gettext("Gallery")
     )}
  end

  @impl true
  def handle_params(%{"uuid" => book_id, "gallery" => gallery_id}, _uri, socket) do
    socket = refresh(socket, book_id, gallery_id)

    socket =
      if socket.assigns.chapter && connected?(socket) && socket.assigns.subscribed != book_id do
        Events.subscribe(book_id)
        assign(socket, :subscribed, book_id)
      else
        socket
      end

    {:noreply, socket}
  end

  @impl true
  def handle_info({event, payload}, socket)
      when event in [:books_book_changed, :books_chapter_saved] do
    if Events.own?(payload) or is_nil(socket.assigns.chapter),
      do: {:noreply, socket},
      else: {:noreply, refresh(socket)}
  end

  # The picker reports to this page: what was chosen is added to the gallery
  # through the same checked write as every other change.
  def handle_info({MediaBrowser, @picker, {:picked, ids}}, socket) do
    socket = close_picker(socket)
    if ids == [], do: {:noreply, socket}, else: save(socket, {:add, ids})
  end

  def handle_info({MediaBrowser, @picker, :pick_cancelled}, socket),
    do: {:noreply, close_picker(socket)}

  def handle_info({MediaBrowser, @picker, {:picker_uploading, busy}}, socket),
    do: {:noreply, assign(socket, uploading: busy == true)}

  # A browser that is no longer rendered must not be sent uploads.
  defp close_picker(%{assigns: %{picking: true}} = socket) do
    MediaBrowser.unregister_browser(@picker)
    assign(socket, picking: false, library: nil, uploading: false)
  end

  defp close_picker(socket), do: socket

  defp refresh(socket), do: refresh(socket, socket.assigns.book.uuid, socket.assigns.chapter.uuid)

  defp refresh(socket, book_id, gallery_id) do
    scope = socket.assigns[:phoenix_kit_current_scope]

    with {:ok, book} <- Books.fetch_book(scope, book_id),
         {:ok, %{kind: "gallery"} = chapter} <- Chapters.fetch_chapter(book, gallery_id) do
      socket
      |> assign(
        book: book,
        chapter: chapter,
        id: "gallery-#{chapter.uuid}",
        can_write: Books.can?(book.role, :write),
        page_title: chapter.title,
        page_crumbs: [
          %{label: Book.title_in(book, BookForm.viewing_language()), path: Paths.book(book.uuid)}
        ]
      )
      |> load()
    else
      _ ->
        socket
        |> put_flash(:error, Errors.message(:not_found))
        |> push_navigate(to: Paths.index())
    end
  end

  defp load(socket) do
    gallery = Galleries.settings(socket.assigns.chapter)

    files =
      Galleries.library_images(
        socket.assigns.phoenix_kit_current_scope,
        socket.assigns.book,
        Enum.map(gallery["images"], & &1["file"])
      )

    by_id = Map.new(files, &{&1.uuid, &1})

    photos =
      for image <- gallery["images"], file = by_id[image["file"]], file do
        %{
          id: image["id"],
          src: file.url,
          thumb: file.thumb,
          alt: image["alt"],
          caption: if(gallery["captions"], do: image["caption"])
        }
      end

    assign(socket,
      sortable: socket.assigns.can_write && length(gallery["images"]) > 1,
      photos: photos,
      photo_index: photos |> Enum.with_index() |> Map.new(fn {photo, i} -> {photo.id, i} end),
      by_id: by_id,
      gallery: gallery,
      pages: Galleries.pages(gallery)
    )
  end

  @impl true
  def handle_event("properties", %{"chapter" => attrs}, socket) do
    %{phoenix_kit_current_scope: scope, book: book, chapter: chapter} = socket.assigns

    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         {:ok, current} <- Chapters.fetch_chapter(book, chapter.uuid),
         {:ok, updated} <-
           Chapters.rename_chapter(
             scope,
             book,
             current,
             Map.take(attrs, ["title", "include_in_contents"])
           ) do
      Activity.log(socket, "chapter.renamed", "chapter", updated.uuid, %{book_uuid: book.uuid})
      Events.book_changed(book.uuid)
      {:noreply, socket |> assign(error: nil) |> refresh()}
    else
      {:error, reason} -> failed(socket, reason)
    end
  end

  def handle_event("layout", %{"gallery" => attrs}, socket), do: save(socket, {:layout, attrs})
  def handle_event("order", params, socket), do: save(socket, {:order, params["ordered_ids"]})
  def handle_event("remove", %{"id" => id}, socket), do: save(socket, {:remove, id})

  def handle_event("edit_image", %{"id" => id}, socket) do
    if socket.assigns.can_write and Enum.any?(socket.assigns.gallery["images"], &(&1["id"] == id)),
      do: {:noreply, assign(socket, editing: id, error: nil)},
      else: {:noreply, socket}
  end

  def handle_event("close_image", _, socket), do: {:noreply, assign(socket, editing: nil)}

  def handle_event("details", %{"image" => %{"id" => id} = attrs}, socket),
    do: save(socket, {:details, id, attrs})

  # Closing the dialog while a file is on its way would drop the upload.
  def handle_event("close", _, %{assigns: %{uploading: true}} = socket), do: {:noreply, socket}
  def handle_event("close", _, socket), do: {:noreply, close_picker(socket)}

  def handle_event("pick", _, socket) do
    scope = socket.assigns.phoenix_kit_current_scope

    with {:ok, book} <- Books.fetch_book(scope, socket.assigns.book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, library} <- Galleries.library(scope, book, create: true) do
      {:noreply, assign(socket, book: book, picking: true, library: library, error: nil)}
    else
      {:error, reason} -> failed(socket, reason)
    end
  end

  defp save(socket, operation) do
    %{phoenix_kit_current_scope: scope, book: book, chapter: chapter} = socket.assigns

    case Galleries.update(scope, book, chapter, operation) do
      {:ok, updated} ->
        Activity.log(socket, "gallery.updated", "chapter", updated.uuid, %{book_uuid: book.uuid})
        Events.book_changed(book.uuid)

        {:noreply, socket |> assign(chapter: updated, editing: nil, error: nil) |> load()}

      {:error, reason} ->
        failed(socket, reason)
    end
  end

  defp failed(socket, reason) do
    socket = refresh(socket)
    {:noreply, socket |> assign(:error, Errors.message(reason)) |> update(:generation, &(&1 + 1))}
  end

  defp grid("stacked"), do: "grid-cols-1 grid-rows-2"
  defp grid("side"), do: "grid-cols-2 grid-rows-1"
  defp grid("grid"), do: "grid-cols-2 grid-rows-2"
  defp grid(_), do: "grid-cols-1 grid-rows-1"

  defp sizes do
    [
      {gettext("Full"), "full"},
      {gettext("Large"), "large"},
      {gettext("Medium"), "medium"},
      {gettext("Small"), "small"}
    ]
  end

  # The frame in the preview: the same shares and places the typeset page uses.
  defp frame_width("small"), do: "w-1/2"
  defp frame_width("medium"), do: "w-[70%]"
  defp frame_width("large"), do: "w-[85%]"
  defp frame_width(_), do: "w-full"

  defp frame_height("small"), do: "h-1/2"
  defp frame_height("medium"), do: "h-[70%]"
  defp frame_height("large"), do: "h-[85%]"
  defp frame_height(_), do: "h-full"

  defp frame_down("center"), do: "items-center"
  defp frame_down("bottom"), do: "items-end"
  defp frame_down(_), do: "items-start"

  defp frame_across("left"), do: "justify-start"
  defp frame_across("right"), do: "justify-end"
  defp frame_across(_), do: "justify-center"

  # A caption in the preview, set as the typeset page sets it.
  defp caption_place("above"), do: "order-first"
  defp caption_place("over"), do: "absolute inset-x-0 bottom-0 bg-black/65 text-white"
  defp caption_place(_), do: ""

  defp caption_align(side, _held) when side in ~w(left center right), do: "text-#{side}"
  defp caption_align(_, held) when held in ~w(left right), do: "text-#{held}"
  defp caption_align(_, _), do: "text-center"

  defp caption_size("small"), do: "text-[0.625rem]"
  defp caption_size("large"), do: "text-sm"
  defp caption_size(_), do: "text-xs"

  defp position("left"), do: "object-left"
  defp position("right"), do: "object-right"
  defp position("top"), do: "object-top"
  defp position("bottom"), do: "object-bottom"
  defp position(_), do: "object-center"

  attr(:id, :string, required: true)
  attr(:option, :string, required: true)
  attr(:label, :string, required: true)
  attr(:value, :string, required: true)
  attr(:options, :list, required: true)

  # One choice of the page's design: its label and its list, on a line.
  defp choice(assigns) do
    ~H"""
    <label class="flex items-center gap-2 text-sm">
      <span class="w-28 shrink-0 text-base-content/70">{@label}</span>
      <select id={@id} name={"gallery[#{@option}]"} class="select select-sm min-w-0 flex-1">
        <option :for={{label, name} <- @options} value={name} selected={name == @value}>
          {label}
        </option>
      </select>
    </label>
    """
  end

  attr(:option, :string, required: true)
  attr(:label, :string, required: true)
  attr(:checked, :boolean, required: true)

  # One switch of the page's design. The hidden field is what an unticked
  # box sends: the layout form always sends every option.
  defp switch(assigns) do
    ~H"""
    <label class="flex items-center gap-2 text-sm">
      <input type="hidden" name={"gallery[#{@option}]"} value="false" />
      <input
        class="checkbox checkbox-sm"
        type="checkbox"
        name={"gallery[#{@option}]"}
        value="true"
        checked={@checked}
      />
      {@label}
    </label>
    """
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        picker: @picker,
        noted: assigns[:gallery] && (assigns.gallery["captions"] || assigns.gallery["credits"]),
        drawn: assigns[:gallery] && Galleries.drawn(assigns.gallery),
        full: assigns[:gallery] && assigns.gallery["full_page"] == true
      )

    ~H"""
    <div :if={@chapter} id={@id} class="flex flex-col px-4 py-6 gap-6">
      <.link navigate={Paths.book(@book.uuid)} class="link self-start">{gettext("Book outline")}</.link>
      <p :if={@error} role="alert" class="alert alert-error">{@error}</p>
      <div class="flex flex-col gap-6 xl:flex-row xl:items-start">
        <div class="flex min-w-0 flex-1 flex-col gap-6">
          <section class="flex flex-col gap-3">
            <div class="flex flex-wrap items-center gap-x-3 gap-y-1">
              <h2 class="text-lg font-semibold">{gettext("Images")}</h2>
              <span :if={@pages != []} class="badge badge-ghost badge-sm">
                {length(@gallery["images"])}
              </span>
              <span :if={@sortable} class="text-sm text-base-content/60">
                {gettext("Drag to change the order.")}
              </span>
              <button
                :if={@can_write}
                type="button"
                class="btn btn-primary btn-sm ml-auto"
                phx-click="pick"
              >
                <.icon name="hero-plus" class="size-4" /> {gettext("Add images")}
              </button>
            </div>
            <p
              :if={@pages == []}
              class="rounded-box border border-dashed border-base-300 p-8 text-center text-base-content/70"
            >
              {gettext("This gallery has no images yet.")}
            </p>
            <.draggable_list
              :if={@pages != []}
              id={"#{@id}-images-#{@sortable}-#{@generation}"}
              cols="grid-cols-3 sm:grid-cols-4 lg:grid-cols-6 2xl:grid-cols-8"
              draggable={@sortable}
              items={@gallery["images"]}
              item_id={& &1["id"]}
              on_reorder="order"
            >
              <:item :let={image}>
                <div class="group relative aspect-square overflow-hidden rounded-box bg-base-200">
                  <img
                    :if={file = @by_id[image["file"]]}
                    src={file.thumb}
                    alt={image["alt"]}
                    title={file.name}
                    draggable="false"
                    loading="lazy"
                    class="block h-full w-full select-none object-cover"
                  />
                  <span :if={!@by_id[image["file"]]} class="p-2 text-sm">{gettext("Image unavailable")}</span>
                  <button
                    :if={index = @photo_index[image["id"]]}
                    type="button"
                    phx-click={PhotoGallery.open("#{@id}-lightbox", index)}
                    class="sortable-ignore absolute left-1 top-1 btn btn-circle btn-sm"
                    aria-label={gettext("Preview image")}
                    title={gettext("Preview image")}
                  >
                    <.icon name="hero-eye" class="size-4" />
                  </button>
                  <.table_row_menu
                    :if={@can_write}
                    id={"actions-#{image["id"]}"}
                    label={gettext("Image actions")}
                    class="sortable-ignore !absolute right-1 top-1"
                    trigger_class="bg-base-100"
                    trigger_size="sm"
                  >
                    <.table_row_menu_button
                      phx-click="edit_image"
                      phx-value-id={image["id"]}
                      icon="hero-pencil"
                      label={gettext("Image details")}
                    />
                    <.table_row_menu_button
                      phx-click="remove"
                      phx-value-id={image["id"]}
                      icon="hero-x-mark"
                      label={gettext("Remove from gallery")}
                    />
                  </.table_row_menu>
                </div>
              </:item>
            </.draggable_list>
          </section>
          <section :if={@pages != []} class="flex flex-col gap-3">
            <div class="flex flex-wrap items-baseline gap-x-3 gap-y-1">
              <h2 class="text-lg font-semibold">{gettext("Page preview")}</h2>
              <span class="text-sm text-base-content/60">
                {gettext("A sketch of each page. The Pages tab shows the book as it is typeset.")}
              </span>
              <.link navigate={Paths.pages(@book.uuid)} class="link text-sm ml-auto">
                {gettext("Open Pages")}
              </.link>
            </div>
            <div class="grid grid-cols-2 gap-4 rounded-box bg-base-200 p-4 sm:grid-cols-3 sm:p-6 2xl:grid-cols-4">
              <div :for={{page, number} <- Enum.with_index(@pages, 1)}>
                <div class={[
                  "flex aspect-[2/3] flex-col overflow-hidden bg-white text-black shadow ring-1 ring-black/10",
                  !@drawn["full_page"] && "p-3"
                ]}>
                  <p
                    :if={number == 1 && @drawn["title"]}
                    class="shrink-0 truncate pb-3 pt-4 text-base"
                  >
                    {@chapter.title}
                  </p>
                  <div class={[
                    "flex min-h-0 flex-1",
                    frame_down(@drawn["vertical"]),
                    frame_across(@drawn["horizontal"])
                  ]}>
                    <div class={[
                      "grid min-h-0 min-w-0",
                      !@drawn["full_page"] && "gap-2",
                      grid(@drawn["layout"]),
                      frame_width(@drawn["width"]),
                      frame_height(@drawn["height"])
                    ]}>
                      <figure
                        :for={image <- page}
                        class="relative flex min-h-0 min-w-0 flex-col overflow-hidden"
                      >
                        <img
                          :if={file = @by_id[image["file"]]}
                          src={file.url}
                          alt={image["alt"]}
                          loading="lazy"
                          class={[
                            "min-h-0 w-full flex-1",
                            if(@drawn["fit"] == "cover",
                              do: "object-cover",
                              else: "object-contain"
                            ),
                            position(image["position"])
                          ]}
                        />
                        <span :if={!@by_id[image["file"]]}>{gettext("Image unavailable")}</span>
                        <figcaption
                          :if={
                            (@drawn["captions"] && image["caption"] != "") ||
                              (@drawn["credits"] && image["credit"] != "")
                          }
                          class={[
                            "px-2 py-1 break-words",
                            caption_place(@drawn["caption_place"]),
                            caption_align(@drawn["caption_align"], image["position"]),
                            caption_size(@drawn["caption_size"]),
                            @drawn["caption_style"] != "regular" && "italic"
                          ]}
                        >
                          <span :if={@drawn["captions"]}>{image["caption"]}</span>
                          <small
                            :if={@drawn["credits"]}
                            class={[
                              "not-italic opacity-70",
                              if(@drawn["credit_line"], do: "block", else: "ms-1")
                            ]}
                          >{image["credit"]}</small>
                        </figcaption>
                      </figure>
                    </div>
                  </div>
                </div>
                <p class="mt-1 text-center text-sm text-base-content/60">
                  {gettext("Page %{number}", number: number)}
                </p>
              </div>
            </div>
          </section>
        </div>
        <aside
          :if={@can_write}
          class="flex w-full shrink-0 flex-col gap-5 xl:sticky xl:top-4 xl:w-80"
        >
          <.form
            :let={f}
            for={to_form(Chapters.change_chapter(@chapter))}
            id="gallery-properties"
            phx-change="properties"
            phx-submit="properties"
          >
            <fieldset class="flex flex-col gap-2">
              <legend class="mb-2 text-sm font-medium">{gettext("Gallery")}</legend>
              <label class="flex items-center gap-2 text-sm">
                <span class="w-28 shrink-0 text-base-content/70">{gettext("Title")}</span>
                <input
                  type="text"
                  id={f[:title].id}
                  name={f[:title].name}
                  value={f[:title].value}
                  class="input input-sm min-w-0 flex-1"
                  phx-debounce="blur"
                  required
                />
              </label>
              <label class="flex items-center gap-2 text-sm">
                <span class="w-28 shrink-0 text-base-content/70">{gettext("In contents")}</span>
                <select
                  id={f[:include_in_contents].id}
                  name={f[:include_in_contents].name}
                  class="select select-sm min-w-0 flex-1"
                >
                  <option
                    :for={
                      {label, value} <- [
                        {gettext("Use type default"), ""},
                        {gettext("Include"), "true"},
                        {gettext("Exclude"), "false"}
                      ]
                    }
                    value={value}
                    selected={value == to_string(f[:include_in_contents].value)}
                  >
                    {label}
                  </option>
                </select>
              </label>
            </fieldset>
          </.form>
          <.form
            for={to_form(@gallery, as: :gallery)}
            id={"#{@id}-layout"}
            phx-change="layout"
            class="flex flex-col gap-5"
          >
            <fieldset class="flex flex-col gap-2">
              <legend class="mb-2 text-sm font-medium">{gettext("Page")}</legend>
              <.choice
                id={"#{@id}-page-layout"}
                option="layout"
                label={gettext("Images")}
                value={@gallery["layout"]}
                options={[
                  {gettext("One per page"), "single"},
                  {gettext("Two stacked"), "stacked"},
                  {gettext("Two side by side"), "side"},
                  {gettext("Four in a grid"), "grid"}
                ]}
              />
              <.choice
                id={"#{@id}-fit"}
                option="fit"
                label={gettext("Image sizing")}
                value={@gallery["fit"]}
                options={[{gettext("Fit entire image"), "contain"}, {gettext("Fill frame"), "cover"}]}
              />
              <div class={@full && "opacity-50"}>
                <.switch
                  option="title"
                  label={gettext("Show title on the page")}
                  checked={@gallery["title"]}
                />
              </div>
            </fieldset>
            <fieldset class="flex flex-col gap-2">
              <legend class="mb-2 text-sm font-medium">{gettext("Frame")}</legend>
              <.switch option="full_page" label={gettext("Full page")} checked={@full} />
              <p :if={@full} class="text-sm text-base-content/60">
                {gettext(
                  "The images run to the edges of the page: no margins, header, footer or title, and a caption stands over its image."
                )}
              </p>
              <p :if={!@full} class="text-sm text-base-content/60">
                {gettext("The part of the page the images are arranged in.")}
              </p>
              <div class={["flex flex-col gap-2", @full && "opacity-50"]}>
                <.choice
                  id={"#{@id}-width"}
                  option="width"
                  label={gettext("Width")}
                  value={@gallery["width"]}
                  options={sizes()}
                />
                <.choice
                  id={"#{@id}-height"}
                  option="height"
                  label={gettext("Height")}
                  value={@gallery["height"]}
                  options={sizes()}
                />
                <.choice
                  id={"#{@id}-vertical"}
                  option="vertical"
                  label={gettext("Vertical")}
                  value={@gallery["vertical"]}
                  options={[
                    {gettext("Top"), "top"},
                    {gettext("Center"), "center"},
                    {gettext("Bottom"), "bottom"}
                  ]}
                />
                <.choice
                  id={"#{@id}-horizontal"}
                  option="horizontal"
                  label={gettext("Horizontal")}
                  value={@gallery["horizontal"]}
                  options={[
                    {gettext("Left"), "left"},
                    {gettext("Center"), "center"},
                    {gettext("Right"), "right"}
                  ]}
                />
              </div>
            </fieldset>
            <fieldset class="flex flex-col gap-2">
              <legend class="mb-2 text-sm font-medium">{gettext("Captions")}</legend>
              <.switch
                option="captions"
                label={gettext("Show captions")}
                checked={@gallery["captions"]}
              />
              <.switch option="credits" label={gettext("Show credits")} checked={@gallery["credits"]} />
              <div class={["flex flex-col gap-2", !@noted && "opacity-50"]}>
                <div class={!@gallery["credits"] && @noted && "opacity-50"}>
                  <.switch
                    option="credit_line"
                    label={gettext("Credit on its own line")}
                    checked={@gallery["credit_line"]}
                  />
                </div>
                <div class={@full && @noted && "opacity-50"}>
                  <.choice
                    id={"#{@id}-caption-place"}
                    option="caption_place"
                    label={gettext("Position")}
                    value={@gallery["caption_place"]}
                    options={[
                      {gettext("Below the image"), "below"},
                      {gettext("Above the image"), "above"},
                      {gettext("Over the image"), "over"}
                    ]}
                  />
                </div>
                <.choice
                  id={"#{@id}-caption-align"}
                  option="caption_align"
                  label={gettext("Alignment")}
                  value={@gallery["caption_align"]}
                  options={[
                    {gettext("As the image"), "image"},
                    {gettext("Left"), "left"},
                    {gettext("Center"), "center"},
                    {gettext("Right"), "right"}
                  ]}
                />
                <.choice
                  id={"#{@id}-caption-size"}
                  option="caption_size"
                  label={gettext("Size")}
                  value={@gallery["caption_size"]}
                  options={[
                    {gettext("Small"), "small"},
                    {gettext("Medium"), "medium"},
                    {gettext("Large"), "large"}
                  ]}
                />
                <.choice
                  id={"#{@id}-caption-style"}
                  option="caption_style"
                  label={gettext("Style")}
                  value={@gallery["caption_style"]}
                  options={[{gettext("Italic"), "italic"}, {gettext("Regular"), "regular"}]}
                />
              </div>
              <p class="text-sm text-base-content/60">
                {gettext("A caption and a credit are written per image, under Image details.")}
              </p>
            </fieldset>
          </.form>
        </aside>
      </div>
      <.modal
        :if={@picking && @can_write && @library}
        id={"#{@id}-picker"}
        show
        on_close="close"
        max_width="7xl"
        max_height="85vh"
      >
        <:title>{gettext("Add images from the book's media")}</:title>
        <.live_component
          module={MediaBrowser}
          id={@picker}
          picker
          pick_mode={:multiple}
          only_file_type="image"
          library_uuid={@library.uuid}
          removal_guard={PhoenixKitBooks.Galleries.RemovalGuard}
          phoenix_kit_current_user={assigns[:phoenix_kit_current_user]}
          phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
          parent_uploads={@uploads}
        />
      </.modal>
      <PhotoGallery.photo_gallery
        :if={@photos != []}
        id={"#{@id}-lightbox"}
        photos={@photos}
        thumbnails={false}
      />
      <.modal
        :if={image = @can_write && Enum.find(@gallery["images"], &(&1["id"] == @editing))}
        id={"#{@id}-details"}
        show
        on_close="close_image"
      >
        <:title>{gettext("Image details")}</:title>
        <.form
          for={to_form(image, as: :image)}
          id={"image-#{image["id"]}"}
          phx-submit="details"
          class="grid gap-2 mt-3"
        >
          <input type="hidden" name="image[id]" value={image["id"]} />
          <.input
            :for={
              {key, label} <- [
                {"caption", gettext("Caption")},
                {"credit", gettext("Credit")},
                {"alt", gettext("Alt text")}
              ]
            }
            type="text"
            id={"#{key}-#{image["id"]}"}
            name={"image[#{key}]"}
            label={label}
            value={image[key]}
            maxlength="2000"
          />
          <.select
            id={"crop-#{image["id"]}"}
            name="image[position]"
            value={image["position"]}
            label={gettext("Alignment in its frame")}
            options={[
              {gettext("Center"), "center"},
              {gettext("Top"), "top"},
              {gettext("Bottom"), "bottom"},
              {gettext("Left"), "left"},
              {gettext("Right"), "right"}
            ]}
          />
          <button class="btn btn-primary btn-sm justify-self-start">{gettext("Save")}</button>
        </.form>
      </.modal>
    </div>
    """
  end
end
