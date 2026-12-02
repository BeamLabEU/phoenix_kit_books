defmodule PhoenixKitBooks.Web.GalleryLive do
  @moduledoc "The paginated gallery preview and its image and layout controls."
  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKit.Modules.Storage
  alias PhoenixKitBooks.{Books, Chapters, Errors, Events, Galleries, Paths}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.{Activity, BookForm}
  alias PhoenixKitWeb.Components.Core.PhotoGallery

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       chapter: nil,
       editing: nil,
       picking: false,
       error: nil,
       generation: 0,
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       page_title: gettext("Gallery")
     )}
  end

  defp enable_upload(socket) do
    if socket.assigns[:uploads] do
      socket
    else
      allow_upload(socket, :images,
        accept: ~w(.png .jpg .jpeg .webp),
        max_entries: Storage.max_upload_files(),
        max_file_size: Storage.max_upload_size_mb() * 1_000_000
      )
    end
  end

  @impl true
  def handle_params(%{"uuid" => book_id, "gallery" => gallery_id}, _uri, socket) do
    socket = refresh(socket, book_id, gallery_id)
    if socket.assigns.chapter && connected?(socket), do: Events.subscribe(book_id)
    {:noreply, socket}
  end

  @impl true
  def handle_info({event, payload}, socket)
      when event in [:books_book_changed, :books_chapter_saved] do
    if Events.own?(payload), do: {:noreply, socket}, else: {:noreply, refresh(socket)}
  end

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

    ids =
      if socket.assigns.can_write && socket.assigns.picking,
        do: :all,
        else: Enum.map(gallery["images"], & &1["file"])

    files =
      Galleries.library_images(socket.assigns.phoenix_kit_current_scope, socket.assigns.book, ids)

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
      files: files,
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

  def handle_event("add", params, socket), do: save(socket, {:add, Map.get(params, "files", [])})
  def handle_event("close", _, socket), do: {:noreply, assign(socket, picking: false)}

  def handle_event("pick", _, socket) do
    with {:ok, book} <-
           Books.fetch_book(socket.assigns.phoenix_kit_current_scope, socket.assigns.book.uuid),
         :ok <- Books.authorize(socket.assigns.phoenix_kit_current_scope, book, :write) do
      {:noreply,
       socket |> assign(book: book, picking: true, error: nil) |> enable_upload() |> load()}
    else
      {:error, reason} -> failed(socket, reason)
    end
  end

  def handle_event("validate_upload", _, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :images, ref)}

  def handle_event("upload", _, socket) do
    %{phoenix_kit_current_scope: scope, book: book, chapter: chapter} = socket.assigns

    results =
      consume_uploaded_entries(socket, :images, fn %{path: path}, entry ->
        {:ok, Galleries.upload(scope, book, chapter.uuid, path, entry.client_name)}
      end)

    ids = for {:ok, id} <- results, do: id
    {:noreply, socket} = if ids == [], do: {:noreply, socket}, else: save(socket, {:add, ids})

    case Enum.find(results, &match?({:error, _}, &1)) do
      {:error, reason} -> failed(socket, reason)
      nil -> {:noreply, socket}
    end
  end

  defp save(socket, operation) do
    %{phoenix_kit_current_scope: scope, book: book, chapter: chapter} = socket.assigns

    case Galleries.update(scope, book, chapter, operation) do
      {:ok, updated} ->
        Activity.log(socket, "gallery.updated", "chapter", updated.uuid, %{book_uuid: book.uuid})
        Events.book_changed(book.uuid)

        {:noreply,
         socket |> assign(chapter: updated, picking: false, editing: nil, error: nil) |> load()}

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

  defp position("left"), do: "object-left"
  defp position("right"), do: "object-right"
  defp position("top"), do: "object-top"
  defp position("bottom"), do: "object-bottom"
  defp position(_), do: "object-center"

  @impl true
  def render(assigns) do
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
      <p :if={@error && !@picking} role="alert" class="alert alert-error">{@error}</p>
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
        </.form>
        <button type="button" class="btn btn-primary btn-sm" phx-click="pick">{gettext("Add images")}</button>
      </div>
      <.modal :if={@picking && @can_write} id={"#{@id}-picker"} show on_close="close">
        <:title>{gettext("Book image library")}</:title>
        <p :if={@error} role="alert" class="alert alert-error">{@error}</p>
        <.form
          for={%{}}
          id={"#{@id}-upload"}
          phx-change="validate_upload"
          phx-submit="upload"
          class="space-y-2"
        >
          <label class="block">{gettext("Upload JPEG, PNG or WebP images")}
          <.live_file_input upload={@uploads.images} class="file-input w-full" /></label>
          <div :for={entry <- @uploads.images.entries}>
            {entry.client_name}
            <button
              type="button"
              class="btn btn-ghost btn-xs"
              phx-click="cancel_upload"
              phx-value-ref={entry.ref}
            >{gettext("Remove")}</button>
            <p :for={_ <- upload_errors(@uploads.images, entry)} class="text-error">
              {gettext("Choose a supported image within the upload size limit.")}
            </p>
          </div>
          <p :for={_ <- upload_errors(@uploads.images)} class="text-error">
            {gettext("Select fewer files in this upload.")}
          </p>
          <button
            type="submit"
            class="btn btn-primary btn-sm"
            disabled={@uploads.images.entries == []}
          >{gettext("Upload and add")}</button>
        </.form>
        <.form
          :if={@files != []}
          for={%{}}
          id={"#{@id}-library"}
          phx-submit="add"
          class="mt-4 space-y-3"
        >
          <div class="grid grid-cols-3 gap-2">
            <label :for={file <- @files} class="cursor-pointer rounded border border-base-300 p-2">
              <img src={file.thumb} alt="" loading="lazy" class="h-20 w-full object-contain" />
              <input type="checkbox" name="files[]" value={file.uuid} class="checkbox checkbox-sm" />
              <span class="break-all text-xs">{file.name}</span>
            </label>
          </div>
          <button class="btn btn-primary btn-sm">{gettext("Add selected images")}</button>
        </.form>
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
            label={gettext("Crop alignment")}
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
            "grid aspect-[2/3] overflow-hidden border border-base-300 bg-white text-black",
            grid(@gallery["layout"])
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
          <p class="mt-1 text-sm text-base-content/60">{gettext("Page %{number}", number: number)}</p>
        </div>
      </div>
    </div>
    """
  end
end
