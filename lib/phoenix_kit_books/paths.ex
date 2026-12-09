defmodule PhoenixKitBooks.Paths do
  @moduledoc """
  Centralized path helpers for the Books module.

  Every path goes through `PhoenixKit.Utils.Routes.path/1`, which applies the
  host's URL prefix and locale segment. Never hardcode `"/admin/books"` in a
  LiveView or template: add a helper here and call it.
  """

  alias PhoenixKit.Utils.Routes

  @base "/admin/books"

  @doc "The books list — the module's landing page."
  @spec index() :: String.t()
  def index, do: Routes.path(@base)

  @doc "One book: its chapters."
  @spec book(String.t()) :: String.t()
  def book(uuid), do: Routes.path("#{@base}/#{uuid}")

  @doc """
  A book's properties: title page, copyright and catalogue data.

  `from: :list` says the person came from the books list, which is where
  Save and Cancel then take them back to; otherwise they go to the book.
  """
  @spec properties(String.t(), keyword()) :: String.t()
  def properties(uuid, opts \\ []) do
    path = Routes.path("#{@base}/#{uuid}/properties")
    if opts[:from] == :list, do: path <> "?from=list", else: path
  end

  @doc """
  The properties page for a book that does not exist yet. `new` stands where
  the UUID goes, so the page needs no route of its own.
  """
  @spec new_book() :: String.t()
  def new_book, do: properties("new")

  @doc "The book page with one generated outline item (contents, title page) shown."
  @spec outline_item(String.t(), String.t()) :: String.t()
  def outline_item(book_uuid, uuid),
    do: book(book_uuid) <> "?" <> URI.encode_query(%{"item" => uuid})

  @doc "The properties page opened at one of its sections."
  @spec property_section(String.t(), String.t()) :: String.t()
  def property_section(book_uuid, section) when section in ["title", "copyright"],
    do: properties(book_uuid) <> "?section=" <> section

  @doc "A book's media: the files of its own private library."
  @spec media(String.t()) :: String.t()
  def media(uuid), do: Routes.path("#{@base}/#{uuid}/media")

  @doc "A book's cover: its artwork and the page a printer takes."
  @spec cover(String.t()) :: String.t()
  def cover(uuid), do: Routes.path("#{@base}/#{uuid}/cover")

  @doc "A book's formats: the outputs it is made in and their settings."
  @spec formats(String.t()) :: String.t()
  def formats(uuid), do: Routes.path("#{@base}/#{uuid}/formats")

  @doc """
  A book's pages: the book typeset for one of its PDF formats. `format:` and
  `page:` name the format and the page shown.
  """
  @spec pages(String.t(), keyword()) :: String.t()
  def pages(uuid, opts \\ []) do
    query =
      for key <- [:format, :page], value = opts[key], into: %{}, do: {Atom.to_string(key), value}

    path = Routes.path("#{@base}/#{uuid}/pages")
    if query == %{}, do: path, else: path <> "?" <> URI.encode_query(query)
  end

  @doc "One gallery, its layout and its ordered images."
  def gallery(book_uuid, uuid), do: Routes.path("#{@base}/#{book_uuid}/galleries/#{uuid}")

  @doc "The editor of one chapter."
  @spec chapter(String.t(), String.t()) :: String.t()
  def chapter(book_uuid, chapter_uuid),
    do: Routes.path("#{@base}/#{book_uuid}/chapters/#{chapter_uuid}")
end
