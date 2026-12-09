defmodule PhoenixKitBooks.Editions do
  @moduledoc """
  The files a book was made into: every time a format is generated, the
  result is kept as a file in the book's own Storage library
  (`PhoenixKitBooks.Galleries.library/3`), in the folder `folder_name/0`,
  where the Media tab shows it beside the book's images.

  Only a PDF format can be generated today.

  ## The record is the file

  Nothing in this module's tables says that a format was generated. A
  generated file carries `metadata["books_edition"]`: the format it was made
  for, that format's name at the time, and the number of pages. `list/2`
  reads the library's live files that carry it, so a file a member trashed
  in Media is gone from the list, and one they moved to another folder is
  still in it.

  Each generation is a file of its own, whatever an earlier one holds: they
  are the book's history, and removing one in Media must not touch another.

  Anyone who may open the book may list and download; generating takes the
  right to write, since it adds a file to the library.
  """

  import Ecto.Query

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{File, Folder, URLSigner}
  alias PhoenixKitBooks.{Books, Covers, Formats, Galleries, Pages}
  alias PhoenixKitBooks.Schemas.{Book, Format}

  @folder "Generated"
  @key "books_edition"

  @type edition :: %{
          file_uuid: String.t(),
          format_uuid: String.t() | nil,
          format_name: String.t(),
          name: String.t(),
          pages: non_neg_integer() | nil,
          part: String.t(),
          size: non_neg_integer() | nil,
          at: DateTime.t() | NaiveDateTime.t() | nil,
          url: String.t(),
          open_url: String.t()
        }

  @doc "The name of the library folder generated files are put in."
  @spec folder_name() :: String.t()
  def folder_name, do: @folder

  @doc """
  Generates `format` and keeps the file. Answers the edition, as `list/2`
  would.

  `{:error, :no_storage}` when the site has nowhere to keep a file.
  """
  @spec generate(Books.scope(), Book.t(), Format.t()) ::
          {:ok, edition()}
          | {:error,
             :not_found | :unauthorized | :not_generated | :no_storage | :edition_storage | term()}
  def generate(scope, %Book{} = book, %Format{kind: "pdf"} = format) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, format} <- Formats.fetch(book, format.uuid),
         {:ok, library} <- Galleries.library(scope, book, create: true),
         {:ok, pdf} <- Pages.pdf(book, format),
         {:ok, file} <- store(pdf, file_name(book, format, nil), library, Books.user_uuid(scope)),
         {:ok, file} <- describe(file, format, %{"pages" => page_count(pdf)}) do
      file(library, file)
      {:ok, edition(file)}
    end
  end

  def generate(_scope, %Book{}, %Format{}), do: {:error, :not_generated}

  @doc """
  Generates the book's cover for `format` and keeps the file: the one page a
  printer takes, as wide as the book is thick in that format. With
  `template: true` it is the page's guides alone, for a designer to draw
  over; `labels:` are the guides' words.

  The file says which part it is (`"cover"` or `"template"`) and how many
  pages the book had: a cover is right for that many.
  `{:error, :cover_missing}` when the cover has no artwork yet.
  """
  @spec generate_cover(Books.scope(), Book.t(), Format.t(), keyword()) ::
          {:ok, edition()} | {:error, term()}
  def generate_cover(scope, book, format, opts \\ [])

  def generate_cover(scope, %Book{} = book, %Format{kind: "pdf"} = format, opts) do
    part = if opts[:template], do: "template", else: "cover"

    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, format} <- Formats.fetch(book, format.uuid),
         true <-
           (part == "template" or Covers.artwork?(Covers.read(book))) || {:error, :cover_missing},
         {:ok, library} <- Galleries.library(scope, book, create: true),
         {:ok, pages} <- Pages.count(book, format),
         {:ok, pdf} <- Covers.pdf(book, format, pages, opts),
         {:ok, file} <- store(pdf, file_name(book, format, part), library, Books.user_uuid(scope)),
         {:ok, file} <- describe(file, format, %{"pages" => pages, "part" => part}) do
      file(library, file)
      {:ok, edition(file)}
    end
  end

  def generate_cover(_scope, %Book{}, %Format{}, _opts), do: {:error, :not_generated}

  @doc "The book's generated files, the newest first, for a caller who may open the book."
  @spec list(Books.scope(), Book.t()) :: [edition()]
  def list(scope, %Book{} = book) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         {:ok, %{uuid: library_uuid}} <- Galleries.library(scope, book) do
      from(f in File,
        where:
          f.library_uuid == ^library_uuid and is_nil(f.trashed_at) and f.status != "trashed" and
            fragment("? \\? ?", f.metadata, ^@key),
        order_by: [desc: f.inserted_at, desc: f.uuid]
      )
      |> repo().all()
      |> Enum.map(&edition/1)
    else
      _ -> []
    end
  end

  # ── Keeping the file ───────────────────────────────────────────────

  # Core stores a file from a path.
  defp store(pdf, name, library, user_uuid) do
    path = Path.join(System.tmp_dir!(), "books-edition-#{Ecto.UUID.generate()}.pdf")

    try do
      Elixir.File.write!(path, pdf)

      path
      |> Storage.store_file_in_buckets(
        "document",
        user_uuid,
        :sha256 |> :crypto.hash(pdf) |> Base.encode16(case: :lower),
        "pdf",
        name,
        library_uuid: library.uuid,
        mime_type: "application/pdf",
        dedup: false
      )
      |> stored()
    after
      Elixir.File.rm(path)
    end
  end

  defp stored({:ok, %File{} = file}), do: {:ok, file}
  defp stored({:ok, %File{} = file, _status}), do: {:ok, file}
  defp stored({:error, :no_buckets_configured}), do: {:error, :no_storage}
  defp stored(_other), do: {:error, :edition_storage}

  defp describe(file, format, more) do
    about = Map.merge(%{"format_uuid" => format.uuid, "format_name" => format_name(format)}, more)

    case Storage.update_file_metadata(file, &Map.put(&1, @key, about)) do
      {:ok, file} -> {:ok, file}
      {:error, _reason} -> {:error, :edition_storage}
    end
  end

  # The file is kept whether or not it could be put in the folder: it is
  # found by what it carries, and shows at the library's root otherwise.
  defp file(library, file) do
    with {:ok, folder} <- folder(library, file.user_uuid) do
      Storage.attach_file_to_folder(file, folder.uuid)
    end
  end

  defp folder(library, user_uuid) do
    find = fn ->
      repo().one(
        from(f in Folder,
          where:
            f.library_uuid == ^library.uuid and f.name == ^@folder and is_nil(f.parent_uuid) and
              is_nil(f.trashed_at),
          limit: 1
        )
      )
    end

    with nil <- find.(),
         {:error, _taken} <-
           Storage.create_folder(%{
             name: @folder,
             library_uuid: library.uuid,
             user_uuid: user_uuid
           }),
         nil <- find.() do
      {:error, :edition_storage}
    else
      %Folder{} = folder -> {:ok, folder}
      {:ok, %Folder{} = folder} -> {:ok, folder}
    end
  end

  # ── Naming and reading ─────────────────────────────────────────────

  defp file_name(book, format, part) do
    stamp = Calendar.strftime(DateTime.utc_now(), "%Y-%m-%d %H.%M")

    name =
      [Book.title_in(book, nil), format_name(format), part, stamp]
      |> Enum.filter(& &1)
      |> Enum.map_join(" - ", &plain/1)

    name <> ".pdf"
  end

  # A format's own name, or what it is: the Formats tab has the words for a
  # page size in the reader's language, a file name does not.
  defp format_name(%Format{name: name}) when is_binary(name) and name != "", do: name

  defp format_name(%Format{kind: "pdf"} = format),
    do: "PDF " <> String.upcase(to_string(Formats.settings(format)["size"]))

  defp format_name(%Format{kind: kind}), do: String.upcase(kind)

  # What a file system and a `Content-Disposition` header both take.
  defp plain(text) do
    text
    |> to_string()
    |> String.replace(~r/[\x00-\x1f\\\/:*?"<>|]+/u, " ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
    |> String.slice(0, 80)
    |> case do
      "" -> "book"
      plain -> plain
    end
  end

  # A PDF's page objects each say `/Type /Page`; the tree's nodes say
  # `/Type /Pages`.
  defp page_count(pdf), do: length(Regex.scan(~r{/Type\s*/Page(?![s\w])}, pdf))

  defp edition(%File{} = file) do
    about = Map.get(file.metadata || %{}, @key, %{})
    # `url` downloads the file; `open_url` shows it in the browser's own PDF
    # viewer, in a tab of its own. A page that embeds a PDF in a frame is no
    # substitute: Safari on iOS and iPadOS draws only the first page there.
    url = URLSigner.signed_url(file.uuid, "original", private: true)

    %{
      file_uuid: file.uuid,
      format_uuid: about["format_uuid"],
      format_name: about["format_name"] || "",
      name: file.original_file_name || file.file_name,
      pages: about["pages"],
      part: about["part"] || "book",
      size: file.size,
      at: file.inserted_at,
      url: url <> "?dl=1",
      open_url: url
    }
  end

  defp repo, do: PhoenixKit.RepoHelper.repo()
end
