defmodule PhoenixKitBooks.Galleries do
  @moduledoc "Ordered gallery placements and the private Storage library shared by one book."
  import Ecto.Query

  alias PhoenixKit.Modules.Storage.{File, FileInstance, Libraries, Library, URLSigner}
  alias PhoenixKit.Modules.Storage.Manager
  alias PhoenixKitBooks.Books
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitWeb.Components.Core.MediaThumbnail

  @layouts %{"single" => 1, "stacked" => 2, "side" => 2, "grid" => 4}
  @defaults %{
    "layout" => "single",
    "fit" => "contain",
    "captions" => true,
    "title" => true,
    "width" => "full",
    "height" => "medium",
    "vertical" => "top",
    "horizontal" => "center",
    "full_page" => false,
    "credits" => true,
    "credit_line" => false,
    "caption_place" => "below",
    "caption_align" => "image",
    "caption_size" => "medium",
    "caption_style" => "italic",
    "images" => []
  }
  @positions ~w(center top bottom left right)
  @sizes ~w(small medium large full)
  @verticals ~w(top center bottom)
  @horizontals ~w(left center right)

  @doc """
  The shares of the page a gallery's frame may take, smallest first. The
  frame is the box its images are arranged in: `"width"` and `"height"` each
  hold one of these names, and what a name comes to is decided where the
  page is drawn.
  """
  def sizes, do: @sizes

  @doc "Where the frame stands on the page from top to bottom (`\"vertical\"`)."
  def verticals, do: @verticals

  @doc "Where the frame stands on the page from side to side (`\"horizontal\"`)."
  def horizontals, do: @horizontals

  # What a gallery's page is made of: each option with the names it may
  # hold, and the switches. A caption stands below its image, above it or
  # over its lower edge, and is aligned as its image is held or to a side.
  @choices %{
    "layout" => Map.keys(@layouts),
    "fit" => ~w(contain cover),
    "width" => @sizes,
    "height" => @sizes,
    "vertical" => @verticals,
    "horizontal" => @horizontals,
    "caption_place" => ~w(below above over),
    "caption_align" => ~w(image left center right),
    "caption_size" => ~w(small medium large),
    "caption_style" => ~w(italic regular)
  }
  @switches ~w(captions credits credit_line full_page title)

  @doc """
  Every option of a gallery's page that is a choice from a list, with the
  names it may hold. A name is not a measurement: what one comes to is
  decided where the page is drawn.
  """
  def choices, do: @choices

  @doc "The options of a gallery's page that are on or off."
  def switches, do: @switches

  @doc """
  The settings a gallery's pages are drawn from.

  A full-page gallery runs its images to the edges of the page, so the frame
  is the page, there is no margin for a title or for a caption beside its
  image, and a caption stands over the image. Its own choices for those are
  kept as they were, for when the page is given back its margins.
  """
  def drawn(%{"full_page" => true} = gallery) do
    Map.merge(gallery, %{
      "width" => "full",
      "height" => "full",
      "vertical" => "top",
      "horizontal" => "center",
      "caption_place" => "over",
      "title" => false
    })
  end

  def drawn(gallery), do: gallery

  def settings(chapter), do: Map.merge(@defaults, chapter.gallery || %{})

  def pages(gallery),
    do: Enum.chunk_every(gallery["images"], Map.fetch!(@layouts, gallery["layout"]))

  defp repo, do: PhoenixKit.RepoHelper.repo()
  defp slug(book), do: "books-" <> book.uuid

  defp file_query(book) do
    from(f in File,
      join: l in Library,
      on: f.library_uuid == l.uuid,
      where:
        l.slug == ^slug(book) and l.kind == "system" and l.visibility == "private" and
          is_nil(l.trashed_at),
      where:
        f.file_type == "image" and f.status in ["active", "processing"] and is_nil(f.trashed_at) and
          not f.system_managed
    )
  end

  def library_images(scope, book, ids) when is_list(ids) do
    uuids =
      for id <- ids, {:ok, uuid} <- [Books.cast_uuid(id)], do: uuid

    if uuids == [] do
      []
    else
      case Books.fetch_book(scope, book.uuid) do
        {:ok, current} -> list_images(current, Enum.uniq(uuids))
        _ -> []
      end
    end
  end

  def library_images(_scope, _book, _ids), do: []

  defp list_images(book, ids) do
    files =
      repo().all(
        from(f in file_query(book),
          where: f.uuid in ^ids,
          order_by: [desc: f.inserted_at, asc: f.uuid],
          select: %{uuid: f.uuid, name: f.original_file_name}
        )
      )

    variants = thumbnails(Enum.map(files, & &1.uuid))

    Enum.map(files, fn file ->
      original = URLSigner.signed_url(file.uuid, "original", private: true)

      thumb =
        case Map.get(variants, file.uuid) do
          nil -> original
          name -> URLSigner.signed_url(file.uuid, name, private: true)
        end

      Map.merge(file, %{url: original, thumb: thumb})
    end)
  end

  # What Typst reads. An SVG is left out: it can name other files.
  @typeset_formats ~w(png jpg jpeg gif webp)
  @max_typeset_image 25_000_000
  @max_typeset_images 200_000_000

  @doc """
  The bytes of the book's own images, for typesetting: a map from file UUID
  to `%{name: name, data: bytes}`, where `name` is the UUID and the format's
  extension.

  `variants` are the variant names to take, most wanted first: a page drawn
  for the screen asks for a small one, a PDF for the original. A file of
  another book, a file with no variant in a format Typst reads, one that is
  too large and one storage cannot hand over are left out, as is everything
  past the total size limit. The caller has fetched the book with the
  reader's scope.
  """
  @spec read_images(Book.t(), [term()], [String.t()]) ::
          %{optional(String.t()) => %{name: String.t(), data: binary()}}
  def read_images(%Book{} = book, ids, variants) when is_list(ids) and is_list(variants) do
    case for(id <- ids, {:ok, uuid} <- [Books.cast_uuid(id)], uniq: true, do: uuid) do
      [] ->
        %{}

      uuids ->
        book
        |> typeset_instances(uuids, variants)
        |> Enum.reduce({%{}, 0}, &read_image/2)
        |> elem(0)
    end
  end

  @doc """
  The pixels of the image a typeset document would be given for each of
  `ids`, as `{width, height}`: the same choice `read_images/3` makes for
  `variants`, without reading a file. A file a document would get whose
  size is not known is there with `nil`; one it would not get is left out.
  """
  @spec image_sizes(Book.t(), [term()], [String.t()]) ::
          %{optional(String.t()) => {pos_integer(), pos_integer()} | nil}
  def image_sizes(%Book{} = book, ids, variants) when is_list(ids) and is_list(variants) do
    case for(id <- ids, {:ok, uuid} <- [Books.cast_uuid(id)], uniq: true, do: uuid) do
      [] -> %{}
      uuids -> book |> typeset_instances(uuids, variants) |> Map.new(&{&1.file, pixels(&1)})
    end
  end

  defp pixels(%{width: width, height: height})
       when is_integer(width) and width > 0 and is_integer(height) and height > 0,
       do: {width, height}

  defp pixels(_instance), do: nil

  # For each file, its most wanted variant in a format Typst reads.
  defp typeset_instances(book, uuids, variants) do
    from(i in FileInstance,
      join: f in subquery(file_query(book)),
      on: f.uuid == i.file_uuid,
      where:
        i.file_uuid in ^uuids and i.processing_status == "completed" and
          i.variant_name in ^variants and i.ext in ^@typeset_formats and
          i.size <= ^@max_typeset_image,
      select: %{
        file: i.file_uuid,
        variant: i.variant_name,
        ext: i.ext,
        path: i.file_name,
        size: i.size,
        # The original's own row may not carry its size; the file's does.
        width:
          fragment(
            "CASE WHEN ? = 'original' THEN COALESCE(?, ?) ELSE ? END",
            i.variant_name,
            i.width,
            f.width,
            i.width
          ),
        height:
          fragment(
            "CASE WHEN ? = 'original' THEN COALESCE(?, ?) ELSE ? END",
            i.variant_name,
            i.height,
            f.height,
            i.height
          )
      }
    )
    |> repo().all()
    |> Enum.group_by(& &1.file)
    |> Enum.map(fn {_file, instances} ->
      Enum.min_by(instances, fn i -> Enum.find_index(variants, &(&1 == i.variant)) end)
    end)
    |> Enum.sort_by(& &1.file)
  end

  defp read_image(instance, {images, total}) do
    with true <- total + instance.size <= @max_typeset_images,
         {:ok, data} <- stored_bytes(instance.path) do
      name = instance.file <> "." <> instance.ext
      {Map.put(images, instance.file, %{name: name, data: data}), total + byte_size(data)}
    else
      _ -> {images, total}
    end
  end

  # Storage hands a file over as a temporary copy on disk.
  defp stored_bytes(path) do
    case Manager.retrieve_file(path) do
      {:ok, copy} ->
        result = Elixir.File.read(copy)
        _ = Elixir.File.rm(copy)
        result

      _ ->
        :error
    end
  rescue
    _ -> :error
  catch
    :exit, _ -> :error
  end

  defp thumbnails([]), do: %{}

  defp thumbnails(ids) do
    from(i in FileInstance,
      where:
        i.file_uuid in ^ids and i.processing_status == "completed" and
          i.variant_name in ~w(burned thumbnail_annotated small_square small medium thumbnail),
      select: {i.file_uuid, i.variant_name}
    )
    |> repo().all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {uuid, names} ->
      candidates = Map.new(names, &{&1, &1})
      {uuid, MediaThumbnail.resolve_url(%{file_type: "image", urls: candidates}, :card)}
    end)
  end

  @doc """
  The book's private Storage library, for a caller who may open the book.

  `{:ok, nil}` until the book has one. `create: true` makes it for a caller
  who may write, so a browser or picker has a library to upload into.
  """
  def library(scope, book, opts \\ []) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid) do
      find_library(scope, book, opts[:create] == true)
    end
  end

  defp find_library(scope, book, create?) do
    case Libraries.get_hidden_library_by_slug(slug(book)) do
      nil when create? ->
        with :ok <- Books.authorize(scope, book, :write), do: ensure_library(book)

      library ->
        {:ok, library}
    end
  end

  defp ensure_library(book) do
    repo().transaction(fn ->
      name = slug(book)
      repo().query!("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [name])

      Libraries.get_hidden_library_by_slug(name) ||
        case Libraries.create_system_library(%{name: name, slug: name},
               hidden: true,
               audit: false
             ) do
          {:ok, library} -> library
          {:error, _} -> repo().rollback(:gallery_storage)
        end
    end)
  end

  def update(scope, book, chapter, operation) do
    repo().transaction(fn ->
      with {:ok, current_book} <- Books.fetch_book(scope, book.uuid),
           :ok <- Books.authorize(scope, current_book, :write),
           %Chapter{} = current <-
             repo().one(
               from(c in Chapter,
                 where:
                   c.uuid == ^chapter.uuid and
                     c.book_uuid == ^book.uuid and c.kind == "gallery" and is_nil(c.trashed_at),
                 lock: "FOR UPDATE"
               )
             ),
           true <- current.gallery == chapter.gallery,
           {:ok, gallery} <- change(settings(current), operation, current_book) do
        updated = current |> Ecto.Changeset.change(gallery: gallery) |> repo().update!()

        # A gallery edit is a change to the book: the books list sorts by it.
        repo().update_all(from(b in Book, where: b.uuid == ^book.uuid),
          set: [updated_at: DateTime.utc_now()]
        )

        updated
      else
        nil -> repo().rollback(:not_found)
        false -> repo().rollback(:gallery_changed)
        {:error, reason} -> repo().rollback(reason)
      end
    end)
  end

  # The layout form sends every option; one it left out, or a name the
  # option does not offer, refuses the whole change.
  defp change(g, {:layout, attrs}, _book) when is_map(attrs) do
    chosen = Map.new(@choices, fn {option, _names} -> {option, attrs[option]} end)
    switched = Map.new(@switches, fn option -> {option, attrs[option]} end)

    if Enum.all?(chosen, fn {option, name} -> name in @choices[option] end) and
         Enum.all?(switched, fn {_option, value} -> value in ["true", "false"] end) do
      {:ok,
       g
       |> Map.merge(chosen)
       |> Map.merge(Map.new(switched, fn {option, value} -> {option, value == "true"} end))}
    else
      {:error, :gallery_details}
    end
  end

  defp change(g, {:add, ids}, book) when is_list(ids) and ids != [] do
    cast = Enum.map(ids, &Books.cast_uuid/1)

    with true <- Enum.all?(cast, &match?({:ok, _}, &1)),
         uuids = Enum.map(cast, &elem(&1, 1)),
         true <-
           Enum.sort(Enum.uniq(uuids)) ==
             Enum.sort(
               repo().all(from(f in file_query(book), where: f.uuid in ^uuids, select: f.uuid))
             ) do
      additions =
        Enum.map(
          uuids,
          &%{
            "id" => Ecto.UUID.generate(),
            "file" => &1,
            "caption" => "",
            "credit" => "",
            "alt" => "",
            "position" => "center"
          }
        )

      {:ok, Map.update!(g, "images", &(&1 ++ additions))}
    else
      _ -> {:error, :gallery_image}
    end
  end

  defp change(g, {:order, ids}, _) when is_list(ids) do
    images = Map.new(g["images"], &{&1["id"], &1})

    if Enum.sort(ids) == Enum.sort(Map.keys(images)),
      do: {:ok, Map.put(g, "images", Enum.map(ids, &Map.fetch!(images, &1)))},
      else: {:error, :gallery_changed}
  end

  defp change(g, {:remove, id}, _) do
    {:ok, Map.update!(g, "images", &Enum.reject(&1, fn image -> image["id"] == id end))}
  end

  defp change(g, {:details, id, %{"position" => pos} = attrs}, _) when pos in @positions do
    fields = Map.take(attrs, ~w(caption credit alt position))

    if map_size(fields) == 4 and
         Enum.all?(
           Map.values(fields),
           &(is_binary(&1) and String.valid?(&1) and not String.contains?(&1, <<0>>) and
               String.length(&1) <= 2000)
         ) and Enum.any?(g["images"], &(&1["id"] == id)) do
      {:ok,
       Map.update!(
         g,
         "images",
         &Enum.map(&1, fn image ->
           if image["id"] == id, do: Map.merge(image, fields), else: image
         end)
       )}
    else
      {:error, :gallery_details}
    end
  end

  defp change(_, _, _), do: {:error, :gallery_details}
end
