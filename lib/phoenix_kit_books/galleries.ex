defmodule PhoenixKitBooks.Galleries do
  @moduledoc "Ordered gallery placements and the private Storage library shared by one book."
  import Ecto.Query

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{File, FileInstance, Libraries, Library, URLSigner}
  alias PhoenixKit.Users.Auth
  alias PhoenixKitBooks.{Books, Chapters}
  alias PhoenixKitBooks.Schemas.Chapter
  alias PhoenixKitWeb.Components.Core.MediaThumbnail

  @layouts %{"single" => 1, "stacked" => 2, "side" => 2, "grid" => 4}
  @defaults %{"layout" => "single", "fit" => "contain", "captions" => true, "images" => []}
  @positions ~w(center top bottom left right)

  def settings(chapter), do: Map.merge(@defaults, chapter.gallery)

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

  def library_images(scope, book, ids) do
    with {:ok, current} <- Books.fetch_book(scope, book.uuid),
         true <- ids != :all or Books.can?(current.role, :write) do
      list_images(current, ids)
    else
      _ -> []
    end
  end

  defp list_images(book, ids) do
    query =
      if ids == :all, do: file_query(book), else: where(file_query(book), [f], f.uuid in ^ids)

    files =
      repo().all(
        from(f in query,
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

  def upload(scope, book, chapter_id, path, filename) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, %Chapter{kind: "gallery"}} <- Chapters.fetch_chapter(book, chapter_id),
         {:ok, {ext, mime}} <- image_type(path),
         {:ok, library} <- ensure_library(book) do
      result =
        Storage.store_file_in_buckets(
          path,
          "image",
          Books.user_uuid(scope),
          Auth.calculate_file_hash(path),
          ext,
          Path.basename(filename),
          library_uuid: library.uuid,
          mime_type: mime
        )

      case result do
        {:ok, %{uuid: uuid, library_uuid: id}} when id == library.uuid -> {:ok, uuid}
        {:ok, %{uuid: uuid, library_uuid: id}, :duplicate} when id == library.uuid -> {:ok, uuid}
        {:error, :no_buckets_configured} -> {:error, :gallery_storage}
        _ -> {:error, :gallery_upload}
      end
    else
      {:ok, _chapter} -> {:error, :not_found}
      error -> error
    end
  end

  defp image_type(path) do
    case Elixir.File.open(path, [:read, :binary], &IO.binread(&1, 12)) do
      {:ok, <<137, "PNG\r\n", 26, 10, _::binary>>} -> {:ok, {"png", "image/png"}}
      {:ok, <<255, 216, 255, _::binary>>} -> {:ok, {"jpg", "image/jpeg"}}
      {:ok, <<"RIFF", _::32, "WEBP">>} -> {:ok, {"webp", "image/webp"}}
      _ -> {:error, :gallery_image}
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
        current |> Ecto.Changeset.change(gallery: gallery) |> repo().update!()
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
    if Enum.all?(ids, &match?({:ok, _}, Books.cast_uuid(&1))) and
         Enum.sort(Enum.uniq(ids)) ==
           Enum.sort(
             repo().all(from(f in file_query(book), where: f.uuid in ^ids, select: f.uuid))
           ) do
      additions =
        Enum.map(
          ids,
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
      {:error, :gallery_image}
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
           &(is_binary(&1) and String.valid?(&1) and String.length(&1) <= 2000)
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
