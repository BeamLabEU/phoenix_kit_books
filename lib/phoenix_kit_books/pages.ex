defmodule PhoenixKitBooks.Pages do
  @moduledoc """
  A book typeset for one PDF format: its pages as images, and where each
  block of the text stands on them.

  `typeset/2` reads the book's committed text, writes it as one Typst
  document (`PhoenixKitBooks.Typst.Document`) and has it drawn
  (`PhoenixKitBooks.Typesetter`). A draft nobody made a revision of is not
  in it. The whole book is typeset every time: nothing is reused from an
  earlier run.

  A figure's and a gallery's images are the book's own files, read from its
  media library (`PhoenixKitBooks.Galleries.read_images/3`). One that cannot
  be read is a grey box, and so is every image if Typst refuses one of them.

  A page is kept as a compressed SVG image and opened by `page/2`, which
  also answers the page's **marks**: for every block that has text on the
  page, the rectangle it covers. They are read out of the image, where the
  document had Typst draw a link over each block, and the links are then
  taken out, so the image a person sees has nothing to click in it. The IDs
  inside an image carry its page number, so several pages can be put into one
  HTML document.

  Lengths are in points, the unit of the image's own coordinates.
  """

  alias PhoenixKitBooks.{Chapters, Figures, Galleries, Opaque, Typesetter}
  alias PhoenixKitBooks.Schemas.{Book, Format}
  alias PhoenixKitBooks.Typst.Document

  @enforce_keys [:width, :height, :facing, :count, :images, :targets]
  defstruct [:width, :height, :facing, :count, :images, :targets]

  @type t :: %__MODULE__{
          width: float(),
          height: float(),
          facing: boolean(),
          count: non_neg_integer(),
          images: tuple(),
          targets: Document.targets()
        }

  @typedoc """
  Where one block stands on one page. `id` is the block's ID, or the outline
  item's own UUID for its opening; `item` is the outline item's UUID.
  """
  @type mark :: %{
          id: String.t(),
          item: String.t(),
          x: float(),
          y: float(),
          width: float(),
          height: float()
        }

  @identity {1.0, 0.0, 0.0, 1.0, 0.0, 0.0}

  # An image goes into a page's SVG whole, so the screen gets a small
  # variant; a PDF gets the file as it was uploaded.
  @screen_variants ~w(medium large small original)
  @print_variants ~w(original large medium)

  @doc """
  The book as it stands, typeset for `format`. The caller has already
  fetched the book with the reader's scope.
  """
  @spec typeset(Book.t(), Format.t()) :: {:ok, t()} | {:error, Typesetter.error()}
  def typeset(%Book{} = book, %Format{kind: "pdf"} = format) do
    items = Chapters.read_outline(book)
    targets = book |> Document.source(format, items, marks: true) |> elem(1)

    with {:ok, images} <-
           draw(book, format, items, @screen_variants, &Typesetter.svg/2, marks: true) do
      {width, height} = images |> List.first("") |> size()

      {:ok,
       %__MODULE__{
         width: width,
         height: height,
         facing: PhoenixKitBooks.Formats.settings(format)["facing"] == true,
         count: length(images),
         images: images |> Enum.map(&:zlib.compress/1) |> List.to_tuple(),
         targets: targets
       }}
    end
  end

  @doc """
  The book as a PDF file for `format`, without marks and with the format's
  bleed. A format for a printer gets its images without transparency.
  """
  @spec pdf(Book.t(), Format.t()) :: {:ok, binary()} | {:error, Typesetter.error()}
  def pdf(%Book{} = book, %Format{kind: "pdf"} = format) do
    draw(book, format, Chapters.read_outline(book), @print_variants, &Typesetter.pdf/2,
      bleed: true,
      opaque: PhoenixKitBooks.Formats.settings(format)["print"] == true
    )
  end

  @doc "How many pages the book has for `format`, as a printer would get it."
  @spec count(Book.t(), Format.t()) :: {:ok, non_neg_integer()} | {:error, Typesetter.error()}
  def count(%Book{} = book, %Format{kind: "pdf"} = format) do
    items = Chapters.read_outline(book)

    with {:ok, pages} <-
           draw(book, format, items, @screen_variants, &Typesetter.svg/2, bleed: true) do
      {:ok, length(pages)}
    end
  end

  @doc """
  What a check of the book reads from its pages as a printer would get them
  for `format`: how many there are, and every image with the page it is on
  and the size it is drawn at, in points. The images are named by their
  file's UUID.
  """
  @spec survey(Book.t(), Format.t()) ::
          {:ok,
           %{
             count: non_neg_integer(),
             images: [%{file: String.t(), page: pos_integer(), width: float(), height: float()}]
           }}
          | {:error, Typesetter.error()}
  def survey(%Book{} = book, %Format{kind: "pdf"} = format) do
    items = Chapters.read_outline(book)

    with {:ok, pages} <-
           draw(book, format, items, @screen_variants, &Typesetter.svg/2,
             bleed: true,
             probes: true
           ) do
      numbered = Enum.with_index(pages, 1)

      {:ok,
       %{
         count: length(pages),
         images:
           for({svg, number} <- numbered, image <- placed(svg), do: Map.put(image, :page, number))
       }}
    end
  end

  @doc "The files a book's figures and galleries name, in reading order."
  @spec image_files([PhoenixKitBooks.Schemas.Chapter.t()]) :: [term()]
  def image_files(items) do
    Enum.flat_map(items, fn
      %{kind: "gallery"} = item ->
        for %{"file" => file} <- Galleries.settings(item)["images"], is_binary(file), do: file

      %{content: content} when is_binary(content) ->
        Figures.files(content)

      _ ->
        []
    end)
  end

  # The book with its images. An image Typst cannot read fails the whole
  # document, so a failure is tried once more without any: the pages then
  # show grey boxes where the images go.
  defp draw(book, format, items, variants, typesetter, opts) do
    {opaque, opts} = Keyword.pop(opts, :opaque, false)
    files = Galleries.read_images(book, image_files(items), variants)

    files =
      if opaque,
        do: Map.new(files, fn {uuid, image} -> {uuid, Opaque.image(image)} end),
        else: files

    names = Map.new(files, fn {uuid, %{name: name}} -> {uuid, name} end)
    assets = Map.new(files, fn {_uuid, %{name: name, data: data}} -> {name, data} end)

    {source, _targets} = Document.source(book, format, items, [images: names] ++ opts)

    case typesetter.(source, assets) do
      {:error, _reason} when assets != %{} ->
        {source, _targets} = Document.source(book, format, items, opts)
        typesetter.(source, %{})

      result ->
        result
    end
  end

  @doc """
  One page, counted from 1: its image as inline SVG that fills the width it
  is given, and its marks from the top of the page down.
  """
  @spec page(t(), term()) ::
          {:ok, %{number: pos_integer(), svg: String.t(), marks: [mark()]}} | :error
  def page(%__MODULE__{count: count} = pages, number)
      when is_integer(number) and number >= 1 and number <= count do
    svg = pages.images |> elem(number - 1) |> :zlib.uncompress()
    {:ok, %{number: number, svg: clean(svg, number), marks: marks(svg, pages.targets)}}
  end

  def page(_pages, _number), do: :error

  @doc """
  The pages shown together with page `number`. With facing pages the first
  page stands alone on the right, and every even page has the next one
  beside it.
  """
  @spec spread(t(), integer()) :: [pos_integer()]
  def spread(%__MODULE__{count: 0}, _number), do: []

  def spread(%__MODULE__{count: count, facing: facing}, number) when is_integer(number) do
    number = number |> max(1) |> min(count)

    cond do
      not facing or number == 1 -> [number]
      rem(number, 2) == 0 -> Enum.filter([number, number + 1], &(&1 <= count))
      true -> [number - 1, number]
    end
  end

  @doc "The outline item a mark's ID belongs to, or `nil` for an ID the document did not mark."
  @spec target(t(), term()) :: String.t() | nil
  def target(%__MODULE__{targets: targets}, id) when is_binary(id), do: Map.get(targets, id)
  def target(_pages, _id), do: nil

  # ── The image ──────────────────────────────────────────────────────

  defp size(svg) do
    with [_, box] <- Regex.run(~r/<svg[^>]*\bviewBox="([^"]*)"/, svg),
         [_, _, width, height] <- numbers(box) do
      {width, height}
    else
      _ -> {0.0, 0.0}
    end
  end

  # Without its links, and without the fixed size on the root element, so
  # the image scales to its container. Typst names a glyph by its shape, so
  # two pages share IDs; each page's are given the page's own prefix, for two
  # of them to stand in one HTML document.
  defp clean(svg, number) do
    prefix = "p#{number}-"

    svg
    |> String.replace(~r/<a\b[^>]*>.*?<\/a>/s, "")
    |> String.replace(~r/(\sid="|href="#|url\(#)/, "\\1" <> prefix)
    |> String.replace(~r/\A<svg\b[^>]*>/, fn root ->
      String.replace(root, ~r/\s(?:width|height)="[^"]*"/, "")
    end)
  end

  # ── Marks ──────────────────────────────────────────────────────────

  # A walk over the image's groups, links and rectangles. Each open group
  # or link is on the stack with the transform that holds inside it and the
  # ID of the mark it is in, if any.
  defp marks(svg, targets) do
    prefix = Document.mark_prefix()

    ~r/<(\/?)(g|a|rect)\b([^>]*?)(\/?)>/
    |> Regex.scan(svg, capture: :all_but_first)
    |> Enum.reduce({[{@identity, nil}], %{}}, fn
      ["/", _tag, _attrs, _], {[_ | [_ | _] = rest], found} ->
        {rest, found}

      ["/", _tag, _attrs, _], state ->
        state

      ["", "rect", attrs, _], {[{matrix, id} | _] = stack, found} when is_binary(id) ->
        {stack, add(found, id, box(attrs, matrix))}

      ["", "rect", _attrs, _], state ->
        state

      ["", tag, attrs, closed], {[{matrix, id} | _] = stack, found} ->
        entry = {compose(matrix, transform(attrs)), mark_id(tag, attrs, prefix, targets) || id}
        if closed == "/", do: {stack, found}, else: {[entry | stack], found}
    end)
    |> elem(1)
    |> Enum.map(fn {id, {x1, y1, x2, y2}} ->
      %{id: id, item: Map.fetch!(targets, id), x: x1, y: y1, width: x2 - x1, height: y2 - y1}
    end)
    |> Enum.sort_by(&{&1.y, &1.x})
  end

  # Every probed image on a page: the same walk, for the links a probe put
  # around an image. Each link is one image, so nothing is joined.
  defp placed(svg) do
    prefix = Document.image_prefix()

    ~r/<(\/?)(g|a|rect)\b([^>]*?)(\/?)>/
    |> Regex.scan(svg, capture: :all_but_first)
    |> Enum.reduce({[{@identity, nil}], []}, fn
      ["/", _tag, _attrs, _], {[_ | [_ | _] = rest], found} ->
        {rest, found}

      ["/", _tag, _attrs, _], state ->
        state

      ["", "rect", attrs, _], {[{matrix, file} | _] = stack, found} when is_binary(file) ->
        {x1, y1, x2, y2} = box(attrs, matrix)
        {stack, [%{file: file, width: x2 - x1, height: y2 - y1} | found]}

      ["", "rect", _attrs, _], state ->
        state

      ["", tag, attrs, closed], {[{matrix, file} | _] = stack, found} ->
        entry = {compose(matrix, transform(attrs)), probed(tag, attrs, prefix) || file}
        if closed == "/", do: {stack, found}, else: {[entry | stack], found}
    end)
    |> elem(1)
    |> Enum.reverse()
  end

  defp probed("a", attrs, prefix) do
    with [_, address] <- Regex.run(~r/\bhref="([^"]*)"/, attrs),
         ^prefix <> name <- address do
      Path.rootname(name)
    else
      _ -> nil
    end
  end

  defp probed(_tag, _attrs, _prefix), do: nil

  defp mark_id("a", attrs, prefix, targets) do
    with [_, address] <- Regex.run(~r/\bhref="([^"]*)"/, attrs),
         ^prefix <> id <- address,
         true <- is_map_key(targets, id) do
      id
    else
      _ -> nil
    end
  end

  defp mark_id(_tag, _attrs, _prefix, _targets), do: nil

  defp add(found, id, {x1, y1, x2, y2} = box) do
    Map.update(found, id, box, fn {a1, b1, a2, b2} ->
      {min(a1, x1), min(b1, y1), max(a2, x2), max(b2, y2)}
    end)
  end

  defp box(attrs, matrix) do
    matrix = compose(matrix, transform(attrs))
    x = attribute(attrs, "x")
    y = attribute(attrs, "y")
    width = attribute(attrs, "width")
    height = attribute(attrs, "height")

    corners =
      for {cx, cy} <- [{x, y}, {x + width, y}, {x, y + height}, {x + width, y + height}],
          do: apply_matrix(matrix, cx, cy)

    {xs, ys} = Enum.unzip(corners)
    {Enum.min(xs), Enum.min(ys), Enum.max(xs), Enum.max(ys)}
  end

  defp attribute(attrs, name) do
    with [_, value] <- Regex.run(~r/\s#{name}="([^"]*)"/, attrs),
         [number | _] <- numbers(value) do
      number
    else
      _ -> 0.0
    end
  end

  defp transform(attrs) do
    case Regex.run(~r/\btransform="([^"]*)"/, attrs) do
      [_, value] ->
        ~r/(matrix|translate|scale)\(([^)]*)\)/
        |> Regex.scan(value, capture: :all_but_first)
        |> Enum.reduce(@identity, fn [kind, arguments], matrix ->
          compose(matrix, matrix(kind, numbers(arguments)))
        end)

      nil ->
        @identity
    end
  end

  defp matrix("matrix", [a, b, c, d, e, f]), do: {a, b, c, d, e, f}
  defp matrix("translate", [x, y]), do: {1.0, 0.0, 0.0, 1.0, x, y}
  defp matrix("translate", [x]), do: {1.0, 0.0, 0.0, 1.0, x, 0.0}
  defp matrix("scale", [x, y]), do: {x, 0.0, 0.0, y, 0.0, 0.0}
  defp matrix("scale", [x]), do: {x, 0.0, 0.0, x, 0.0, 0.0}
  defp matrix(_kind, _numbers), do: @identity

  # `outer` then `inner`: a point inside `inner` as `outer`'s parent sees it.
  defp compose({a1, b1, c1, d1, e1, f1}, {a2, b2, c2, d2, e2, f2}) do
    {a1 * a2 + c1 * b2, b1 * a2 + d1 * b2, a1 * c2 + c1 * d2, b1 * c2 + d1 * d2,
     a1 * e2 + c1 * f2 + e1, b1 * e2 + d1 * f2 + f1}
  end

  defp apply_matrix({a, b, c, d, e, f}, x, y), do: {a * x + c * y + e, b * x + d * y + f}

  defp numbers(text) do
    ~r/-?\d*\.?\d+(?:e-?\d+)?/i
    |> Regex.scan(text)
    |> Enum.map(fn [number] ->
      case Float.parse(String.replace(number, ~r/\A(-?)\./, "\\g{1}0.")) do
        {value, _} -> value
        :error -> 0.0
      end
    end)
  end
end
