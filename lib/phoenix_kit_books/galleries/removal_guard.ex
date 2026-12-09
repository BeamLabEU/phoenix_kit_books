defmodule PhoenixKitBooks.Galleries.RemovalGuard do
  @moduledoc """
  Tells core's media browser which galleries a file is in before it is
  removed, so a picture a gallery shows is not trashed from under it. A
  book's cover holds its images the same way.

  The browsers of a book's library name this module in their `removal_guard`
  attribute. With a place the browser refuses and lists the galleries, each a
  link to its editor; the person takes the image out there and tries again.
  A gallery in the trash does not hold a file back.

  A gallery of a book the person may not open is answered without a label,
  which the browser shows as "not available to you".
  """
  @behaviour PhoenixKit.Modules.Storage.RemovalGuard

  use Gettext, backend: PhoenixKitBooks.Gettext

  import Ecto.Query

  alias PhoenixKit.Modules.Storage.{File, Library}
  alias PhoenixKitBooks.{Books, Covers, Paths}
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitBooks.Web.BookForm

  @slug_prefix "books-"

  @impl true
  def places([], _ctx), do: []

  def places(file_uuids, %{scope: scope}) do
    by_book = files_by_book(file_uuids)
    galleries = galleries(Map.keys(by_book))

    books = Map.new(Map.keys(by_book), &{&1, Books.fetch_book(scope, &1)})
    viewing = BookForm.viewing_language()

    in_galleries =
      for chapter <- galleries,
          used = used_files(chapter),
          file_uuid <- Map.fetch!(by_book, chapter.book_uuid),
          String.downcase(file_uuid) in used do
        place(Map.fetch!(books, chapter.book_uuid), chapter, file_uuid, viewing)
      end

    in_galleries ++ on_covers(by_book, books, viewing)
  end

  # A cover's images, whichever way it is brought: the other way's are kept
  # for when the author turns back to it. A book the person may not open is
  # read without them, for the answer alone.
  defp on_covers(by_book, books, viewing) do
    stored = covers(Map.keys(by_book))

    for {book_uuid, file_uuids} <- by_book,
        used = MapSet.new(Map.get(stored, book_uuid, [])),
        file_uuid <- file_uuids,
        String.downcase(file_uuid) in used do
      case Map.fetch!(books, book_uuid) do
        {:ok, book} ->
          %{
            file_uuid: file_uuid,
            label: gettext("Cover"),
            detail: Book.title_in(book, viewing),
            href: Paths.cover(book.uuid)
          }

        _error ->
          %{file_uuid: file_uuid, label: nil, detail: nil, href: nil}
      end
    end
  end

  defp covers(book_uuids) do
    from(b in Book,
      where: b.uuid in ^book_uuids and is_nil(b.trashed_at),
      select: struct(b, [:uuid, :settings])
    )
    |> repo().all()
    |> Map.new(fn book ->
      cover = Covers.read(book)
      {book.uuid, for(slot <- Covers.slots(), file = cover[slot], do: String.downcase(file))}
    end)
  end

  # %{book_uuid => [file_uuid]} for the files that are in a book's library.
  defp files_by_book(file_uuids) do
    file_uuids
    |> valid_uuids()
    |> query_book_files()
    |> Enum.reduce(%{}, &add_book_file/2)
  end

  defp valid_uuids(ids) do
    for id <- ids, {:ok, uuid} <- [Books.cast_uuid(id)], do: uuid
  end

  defp query_book_files([]), do: []

  defp query_book_files(uuids) do
    repo().all(
      from(f in File,
        join: l in Library,
        on: f.library_uuid == l.uuid,
        where:
          f.uuid in ^uuids and l.kind == "system" and l.visibility == "private" and
            is_nil(l.trashed_at) and like(l.slug, ^"#{@slug_prefix}%"),
        select: {l.slug, f.uuid}
      )
    )
  end

  defp add_book_file({slug, file_uuid}, acc) do
    case Books.cast_uuid(String.replace_prefix(slug, @slug_prefix, "")) do
      {:ok, book_uuid} -> Map.update(acc, book_uuid, [file_uuid], &[file_uuid | &1])
      :error -> acc
    end
  end

  defp galleries([]), do: []

  defp galleries(book_uuids) do
    repo().all(
      from(c in Chapter,
        where: c.book_uuid in ^book_uuids and c.kind == "gallery" and is_nil(c.trashed_at),
        order_by: [asc: c.position],
        select: struct(c, [:uuid, :book_uuid, :title, :gallery])
      )
    )
  end

  defp used_files(chapter) do
    for %{"file" => file} when is_binary(file) <- Map.get(chapter.gallery || %{}, "images", []),
        into: MapSet.new(),
        do: String.downcase(file)
  end

  defp place({:ok, book}, chapter, file_uuid, viewing) do
    %{
      file_uuid: file_uuid,
      label: chapter.title,
      detail: Book.title_in(book, viewing),
      href: Paths.gallery(book.uuid, chapter.uuid)
    }
  end

  defp place(_error, _chapter, file_uuid, _viewing) do
    %{file_uuid: file_uuid, label: nil, detail: nil, href: nil}
  end

  defp repo, do: PhoenixKit.RepoHelper.repo()
end
