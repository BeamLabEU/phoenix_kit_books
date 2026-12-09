defmodule PhoenixKitBooks.Covers do
  @moduledoc """
  A book's cover: the artwork the author brings, and the one wide page a
  printer takes, made from it for a PDF format.

  The artwork is the book's, kept in `settings["cover"]`: either two images,
  one for the front and one for the back, with a spine this module sets
  between them (a colour, and the title and the author when the book is
  thick enough), or one image that runs from the back over the spine to the
  front. The images are files of the book's own library.

  The page is a format's: `geometry/2` gives its size from the format's
  trimmed page, its paper and the number of pages the book has in it, since
  the spine is as wide as the pages are thick. `preview/4` and `pdf/4`
  typeset it.

  ## The numbers

  They are KDP's, from its help pages "Create a Paperback Cover" and
  "Barcodes", read 2026-12-09: a page of white paper is 0.002252 in thick,
  of cream 0.0025 in, of premium colour 0.002347 in; the cover bleeds
  0.125 in past the trim on every outside edge; text stays 0.125 in inside
  the trim; a spine has text from 79 pages, kept 0.0625 in from its folds;
  the barcode's place is 2 × 1.2 in, 0.25 in from the spine and the trim.
  """

  alias PhoenixKitBooks.{Books, Formats, Galleries, Opaque, Typesetter}
  alias PhoenixKitBooks.Schemas.{Book, Format}
  alias PhoenixKitBooks.Typst

  @typedoc "A book's cover, every option present."
  @type t :: %{optional(String.t()) => String.t() | boolean() | nil}

  @typedoc "The one page of a cover, in micrometres."
  @type geometry :: %{
          trim: {pos_integer(), pos_integer()},
          bleed: pos_integer(),
          safe: pos_integer(),
          spine: non_neg_integer(),
          pages: non_neg_integer(),
          width: pos_integer(),
          height: pos_integer(),
          spine_text: boolean(),
          spine_margin: pos_integer(),
          barcode: %{x: integer(), y: integer(), width: pos_integer(), height: pos_integer()}
        }

  @modes ~w(two one)
  @inks ~w(dark light)
  @slots ~w(front back wrap)
  @defaults %{
    "mode" => "two",
    "front" => nil,
    "back" => nil,
    "wrap" => nil,
    "color" => "#ffffff",
    "ink" => "dark",
    "spine_text" => true
  }

  # A page's thickness by paper, in nanometres.
  @thickness %{"white" => 57_201, "cream" => 63_500, "color" => 57_201, "color_premium" => 59_614}
  @bleed 3_175
  @safe 3_175
  @spine_margin 1_588
  @spine_text_pages 79
  @barcode {50_800, 30_480}
  @barcode_off 6_350

  @screen_variants ~w(medium large small original)
  @print_variants ~w(original large medium)

  @doc "The ways a cover's artwork is brought: two images, or one."
  @spec modes() :: [String.t()]
  def modes, do: @modes

  @doc "What a spine's text may be set in."
  @spec inks() :: [String.t()]
  def inks, do: @inks

  @doc "The images a cover may hold."
  @spec slots() :: [String.t()]
  def slots, do: @slots

  @doc "The book's cover, every option present: what is stored and holds, over the defaults."
  @spec read(Book.t()) :: t()
  def read(%Book{settings: settings}) do
    stored =
      case settings do
        %{"cover" => %{} = stored} -> stored
        _ -> %{}
      end

    Map.new(@defaults, fn {option, default} ->
      case check(option, Map.get(stored, option)) do
        {:ok, value} -> {option, value}
        :error -> {option, default}
      end
    end)
  end

  @doc "The files the cover shows, in the way it is brought."
  @spec files(t()) :: [String.t()]
  def files(%{"mode" => "one"} = cover), do: Enum.filter([cover["wrap"]], & &1)
  def files(cover), do: Enum.filter([cover["front"], cover["back"]], & &1)

  @doc "Whether the cover has the artwork its way needs: the one image, or a front."
  @spec artwork?(t()) :: boolean()
  def artwork?(%{"mode" => "one"} = cover), do: is_binary(cover["wrap"])
  def artwork?(cover), do: is_binary(cover["front"])

  @doc """
  The picture that stands for the book where a small one is shown, for a
  caller who may open the book: the front image, or the one image, whose
  right-hand side is the front (`side: :right`). `nil` for a book without
  that artwork, or whose image is no longer in its library.
  """
  @spec front(Books.scope(), Book.t()) :: %{url: String.t(), side: :whole | :right} | nil
  def front(scope, %Book{} = book) do
    cover = read(book)

    {file, side} =
      if cover["mode"] == "one", do: {cover["wrap"], :right}, else: {cover["front"], :whole}

    with true <- is_binary(file),
         [%{thumb: url}] <- Galleries.library_images(scope, book, [file]) do
      %{url: url, side: side}
    else
      _ -> nil
    end
  end

  @doc """
  Changes the cover's options from a form: `mode`, `color`, `ink` and
  `spine_text`. Whoever may write the book may. An option the form did not
  send keeps what it had.
  """
  @spec change(Books.scope(), Book.t(), map()) ::
          {:ok, Book.t()} | {:error, :not_found | :unauthorized | {:cover_fields, [String.t()]}}
  def change(scope, %Book{} = book, %{} = params) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, cover} <- cast(read(book), Map.take(params, ~w(mode color ink spine_text))) do
      Books.put_setting(book, "cover", cover)
    end
  end

  @doc """
  Puts an image of the book's library in one of the cover's places, or takes
  the place's image out with `nil`.
  """
  @spec set_image(Books.scope(), Book.t(), String.t(), term()) ::
          {:ok, Book.t()} | {:error, :not_found | :unauthorized | {:cover_fields, [String.t()]}}
  def set_image(scope, %Book{} = book, slot, file) when slot in @slots do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, uuid} <- own_image(scope, book, file) do
      Books.put_setting(book, "cover", Map.put(read(book), slot, uuid))
    end
  end

  def set_image(_scope, %Book{}, _slot, _file), do: {:error, {:cover_fields, ["slot"]}}

  defp own_image(_scope, _book, nil), do: {:ok, nil}

  defp own_image(scope, book, file) do
    case Galleries.library_images(scope, book, [file]) do
      [%{uuid: uuid}] -> {:ok, uuid}
      _ -> {:error, {:cover_fields, ["file"]}}
    end
  end

  defp cast(cover, params) do
    {cover, bad} =
      Enum.reduce(params, {cover, []}, fn {option, value}, {cover, bad} ->
        case check(option, switch(option, value)) do
          {:ok, value} -> {Map.put(cover, option, value), bad}
          :error -> {cover, [option | bad]}
        end
      end)

    if bad == [], do: {:ok, cover}, else: {:error, {:cover_fields, Enum.sort(bad)}}
  end

  defp switch("spine_text", "true"), do: true
  defp switch("spine_text", "false"), do: false
  defp switch(_option, value), do: value

  defp check("mode", value) when value in @modes, do: {:ok, value}
  defp check("ink", value) when value in @inks, do: {:ok, value}
  defp check("spine_text", value) when is_boolean(value), do: {:ok, value}

  defp check("color", value) when is_binary(value) do
    if value =~ ~r/\A#[0-9a-fA-F]{6}\z/, do: {:ok, String.downcase(value)}, else: :error
  end

  defp check(slot, nil) when slot in @slots, do: {:ok, nil}

  defp check(slot, value) when slot in @slots do
    case Books.cast_uuid(value) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> :error
    end
  end

  defp check(_option, _value), do: :error

  # ── The page ───────────────────────────────────────────────────────

  @doc """
  The cover's one page for a PDF format's settings and a book of `pages`
  pages: from the left the bleed, the back, the spine, the front and the
  bleed. A printer counts an odd number of pages up to the next even one.
  """
  @spec geometry(map(), non_neg_integer()) :: geometry()
  def geometry(settings, pages) when is_integer(pages) and pages >= 0 do
    {trim_width, trim_height} = Formats.page_size(settings)
    pages = pages + rem(pages, 2)
    spine = round(pages * Map.get(@thickness, settings["paper"], @thickness["white"]) / 1000)
    {barcode_width, barcode_height} = @barcode

    %{
      trim: {trim_width, trim_height},
      bleed: @bleed,
      safe: @safe,
      spine: spine,
      pages: pages,
      width: 2 * @bleed + 2 * trim_width + spine,
      height: 2 * @bleed + trim_height,
      spine_text: pages >= @spine_text_pages,
      spine_margin: @spine_margin,
      # At the foot of the back, beside the spine.
      barcode: %{
        x: @bleed + trim_width - @barcode_off - barcode_width,
        y: @bleed + trim_height - @barcode_off - barcode_height,
        width: barcode_width,
        height: barcode_height
      }
    }
  end

  @doc """
  The spine one image was drawn for, from its pixels: what is left of its
  width, at the cover's height, beside a back and a front with their bleed.
  """
  @spec drawn_spine(geometry(), {pos_integer(), pos_integer()}) :: integer()
  def drawn_spine(%{trim: {trim_width, _}, bleed: bleed, height: height}, {wide, high}),
    do: round(wide * height / high) - 2 * (trim_width + bleed)

  @doc """
  The pixels to the inch each of the cover's images has at the size it is
  printed, by its place. An image whose size is not known is left out.
  """
  @spec resolutions(Book.t(), t(), geometry()) :: %{optional(String.t()) => pos_integer()}
  def resolutions(%Book{} = book, cover, geometry) do
    sizes = Galleries.image_sizes(book, files(cover), @print_variants)
    {trim_width, _} = geometry.trim
    panel = trim_width + geometry.bleed

    for slot <- placed(cover),
        {wide, high} <- [Map.get(sizes, cover[slot]) || :unknown],
        into: %{} do
      # An image fills its place, and one image the cover's height.
      ppi =
        if slot == "wrap",
          do: high / inches(geometry.height),
          else: min(wide / inches(panel), high / inches(geometry.height))

      {slot, round(ppi)}
    end
  end

  @doc "The pixels of each of the cover's images a printer's file would get, by its place."
  @spec image_sizes(Book.t(), t()) :: %{optional(String.t()) => {pos_integer(), pos_integer()}}
  def image_sizes(%Book{} = book, cover) do
    sizes = Galleries.image_sizes(book, files(cover), @print_variants)

    for slot <- placed(cover),
        {_, _} = size <- [Map.get(sizes, cover[slot]) || :unknown],
        into: %{},
        do: {slot, size}
  end

  defp placed(%{"mode" => "one"} = cover), do: Enum.filter(["wrap"], &cover[&1])
  defp placed(cover), do: Enum.filter(~w(front back), &cover[&1])

  defp inches(micrometres), do: micrometres / 25_400

  # ── Typesetting ────────────────────────────────────────────────────

  @doc """
  The cover for `format` and a book of `pages` pages as one SVG image, with
  the guides a designer works to: the trim, the folds, where text is safe
  and where the barcode goes. `labels` are the guides' words.
  """
  @spec preview(Book.t(), Format.t(), non_neg_integer(), keyword()) ::
          {:ok, String.t()} | {:error, Typesetter.error()}
  def preview(%Book{} = book, %Format{kind: "pdf"} = format, pages, opts \\ []) do
    geometry = geometry(Formats.settings(format), pages)
    cover = read(book)
    {names, assets} = images(book, cover, @screen_variants, false)
    opts = [guides: true] ++ Keyword.take(opts, [:labels])
    source = &Typst.Cover.source(book, geometry, cover, [images: &1] ++ opts)

    with {:ok, [svg | _]} <- typeset(&Typesetter.svg/2, source, names, assets) do
      {:ok, svg}
    end
  end

  @doc """
  The cover for `format` and a book of `pages` pages as a PDF for a printer:
  no guides, nothing transparent. With `template: true` it is the guides
  alone, for a designer to draw over.
  """
  @spec pdf(Book.t(), Format.t(), non_neg_integer(), keyword()) ::
          {:ok, binary()} | {:error, Typesetter.error()}
  def pdf(%Book{} = book, %Format{kind: "pdf"} = format, pages, opts \\ []) do
    geometry = geometry(Formats.settings(format), pages)
    cover = read(book)

    if opts[:template] do
      guides = [guides: true, art: false] ++ Keyword.take(opts, [:labels])
      Typesetter.pdf(Typst.Cover.source(book, geometry, cover, guides), %{})
    else
      {names, assets} = images(book, cover, @print_variants, true)
      source = &Typst.Cover.source(book, geometry, cover, images: &1)
      typeset(&Typesetter.pdf/2, source, names, assets)
    end
  end

  # An image Typst cannot read fails the document: it is then made without
  # any, with a grey panel where each goes.
  defp typeset(typesetter, source, names, assets) do
    case typesetter.(source.(names), assets) do
      {:error, _reason} when assets != %{} -> typesetter.(source.(%{}), %{})
      result -> result
    end
  end

  defp images(book, cover, variants, opaque) do
    files = Galleries.read_images(book, files(cover), variants)

    files =
      if opaque,
        do: Map.new(files, fn {uuid, image} -> {uuid, Opaque.image(image)} end),
        else: files

    {Map.new(files, fn {uuid, %{name: name}} -> {uuid, name} end),
     Map.new(files, fn {_uuid, %{name: name, data: data}} -> {name, data} end)}
  end
end
