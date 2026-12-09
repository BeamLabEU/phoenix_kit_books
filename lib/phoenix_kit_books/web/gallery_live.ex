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

  defp position("left"), do: "object-left"
  defp position("right"), do: "object-right"
  defp position("top"), do: "object-top"
  defp position("bottom"), do: "object-bottom"
  defp position(_), do: "object-center"

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :picker, @picker)

    ~H"""
    <div :if={@chapter} id={@id} class="flex flex-col px-4 py-6 gap-6">
      <.link navigate={Paths.book(@book.uuid)} class="link self-start">{gettext("Book outline")}</.link>
      <.form
        :let={f}
        :if={@can_write}
        for={to_form(Chapters.change_chapter(@chapter))}
        id="gallery-properties"
        phx-submit="properties"
        class="flex flex-wrap gap-3 items-end"
      >
        <.input type="text" field={f[:title]} label={gettext("Title")} required />
        <.select
          field={f[:include_in_contents]}
          label={gettext("Include in table of contents")}
          options={[
            {gettext("Use type default"), ""},
            {gettext("Include"), "true"},
            {gettext("Exclude"), "false"}
          ]}
        />
        <button class="btn btn-ghost btn-sm">{gettext("Save")}</button>
      </.form>
      <p :if={@error} role="alert" class="alert alert-error">{@error}</p>
      <div :if={@can_write} class="flex flex-wrap gap-3 items-end">
        <.form
          for={to_form(@gallery, as: :gallery)}
          id={"#{@id}-layout"}
          phx-change="layout"
          class="flex flex-wrap gap-3 items-end"
        >
          <.select
            id={"#{@id}-page-layout"}
            name="gallery[layout]"
            value={@gallery["layout"]}
            label={gettext("Page layout")}
            options={[
              {gettext("One per page"), "single"},
              {gettext("Two stacked"), "stacked"},
              {gettext("Two side by side"), "side"},
              {gettext("Four in a grid"), "grid"}
            ]}
          />
          <.select
            id={"#{@id}-fit"}
            name="gallery[fit]"
            value={@gallery["fit"]}
            label={gettext("Image sizing")}
            options={[{gettext("Fit entire image"), "contain"}, {gettext("Fill frame"), "cover"}]}
          />
          <label class="flex items-center gap-2"><input
            type="hidden"
            name="gallery[captions]"
            value="false"
          /><input
            class="checkbox"
            type="checkbox"
            name="gallery[captions]"
            value="true"
            checked={@gallery["captions"]}
          />{gettext("Show captions")}</label>
          <label class="flex items-center gap-2"><input
            type="hidden"
            name="gallery[title]"
            value="false"
          /><input
            class="checkbox"
            type="checkbox"
            name="gallery[title]"
            value="true"
            checked={@gallery["title"]}
          />{gettext("Show title on the page")}</label>
          <.select
            id={"#{@id}-width"}
            name="gallery[width]"
            value={@gallery["width"]}
            label={gettext("Frame width")}
            options={sizes()}
          />
          <.select
            id={"#{@id}-height"}
            name="gallery[height]"
            value={@gallery["height"]}
            label={gettext("Frame height")}
            options={sizes()}
          />
          <.select
            id={"#{@id}-vertical"}
            name="gallery[vertical]"
            value={@gallery["vertical"]}
            label={gettext("Vertical position")}
            options={[
              {gettext("Top"), "top"},
              {gettext("Center"), "center"},
              {gettext("Bottom"), "bottom"}
            ]}
          />
          <.select
            id={"#{@id}-horizontal"}
            name="gallery[horizontal]"
            value={@gallery["horizontal"]}
            label={gettext("Horizontal position")}
            options={[
              {gettext("Left"), "left"},
              {gettext("Center"), "center"},
              {gettext("Right"), "right"}
            ]}
          />
        </.form>
        <button type="button" class="btn btn-primary btn-sm" phx-click="pick">{gettext("Add images")}</button>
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
      <p :if={@pages == []} class="text-base-content/70">
        {gettext("This gallery has no images yet.")}
      </p>
      <.draggable_list
        :if={@pages != []}
        id={"#{@id}-images-#{@sortable}-#{@generation}"}
        cols="grid-cols-2 sm:grid-cols-3 lg:grid-cols-4 xl:grid-cols-6"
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
      <h2 :if={@pages != []} class="text-lg font-semibold">{gettext("Page preview")}</h2>
      <div :if={@pages != []} class="grid gap-4 sm:grid-cols-2 lg:grid-cols-3">
        <div :for={{page, number} <- Enum.with_index(@pages, 1)}>
          <div class={[
            "flex aspect-[2/3] overflow-hidden border border-base-300 bg-white p-3 text-black",
            frame_down(@gallery["vertical"]),
            frame_across(@gallery["horizontal"])
          ]}>
            <div class={[
              "grid min-h-0 min-w-0 gap-2",
              grid(@gallery["layout"]),
              frame_width(@gallery["width"]),
              frame_height(@gallery["height"])
            ]}>
              <figure :for={image <- page} class="flex min-h-0 min-w-0 flex-col overflow-hidden">
                <img
                  :if={file = @by_id[image["file"]]}
                  src={file.url}
                  alt={image["alt"]}
                  loading="lazy"
                  class={[
                    "min-h-0 w-full flex-1",
                    if(@gallery["fit"] == "cover", do: "object-cover", else: "object-contain"),
                    position(image["position"])
                  ]}
                />
                <span :if={!@by_id[image["file"]]}>{gettext("Image unavailable")}</span>
                <figcaption
                  :if={(@gallery["captions"] && image["caption"] != "") || image["credit"] != ""}
                  class="px-2 py-1 text-sm break-words"
                >
                  <p :if={@gallery["captions"]}>{image["caption"]}</p><small>{image["credit"]}</small>
                </figcaption>
              </figure>
            </div>
          </div>
          <p class="mt-1 text-sm text-base-content/60">{gettext("Page %{number}", number: number)}</p>
        </div>
      </div>
    </div>
    """
  end
end
