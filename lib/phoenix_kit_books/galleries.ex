defmodule PhoenixKitBooks.Galleries do
  @moduledoc "Ordered gallery placements and the private Storage library shared by one book."
  import Ecto.Query

  alias PhoenixKit.Modules.Storage.{File, FileInstance, Libraries, Library, URLSigner}
  alias PhoenixKitBooks.Books
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitWeb.Components.Core.MediaThumbnail

  @layouts %{"single" => 1, "stacked" => 2, "side" => 2, "grid" => 4}
  @defaults %{"layout" => "single", "fit" => "contain", "captions" => true, "images" => []}
  @positions ~w(center top bottom left right)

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

  defp change(g, {:layout, %{"layout" => layout, "fit" => fit, "captions" => captions}}, _book)
       when is_map_key(@layouts, layout) and fit in ["contain", "cover"] and
              captions in ["true", "false"] do
    {:ok, Map.merge(g, %{"layout" => layout, "fit" => fit, "captions" => captions == "true"})}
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
