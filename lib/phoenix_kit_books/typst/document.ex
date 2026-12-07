defmodule PhoenixKitBooks.Typst.Document do
  @moduledoc """
  A whole book as one Typst document, for one PDF format.

  `source/4` takes the book, the PDF format and the outline items with their
  text, and answers the Typst source and its **targets**: a map from every ID
  the document marks to the outline item it belongs to. An ID is a block's,
  or an outline item's own UUID for that item's opening.

  The document has three parts:

    1. the page, from the format's settings: size, margins, facing pages;
    2. the book's look, which is the same for every book until a book has a
       layout of its own: type, paragraphs, chapter openings, running heads;
    3. the outline in reading order. A written item is its opening and its
       text (`PhoenixKitBooks.Typst.Emitter`); a title page, a copyright page
       and the contents are made from the book's properties and outline.

  With `marks: true` every marked piece is wrapped in a link whose address is
  `mark_prefix/0` and the ID. Typst draws a link as a rectangle over what it
  covers, which is how `PhoenixKitBooks.Pages` learns where each block stands
  on a page. A document for print is made without marks.

  Bleed is not drawn: the page is the trimmed page.
  """

  alias PhoenixKitBooks.{Blocks, Formats, Galleries}
  alias PhoenixKitBooks.Schemas.{Book, Chapter, Format}
  alias PhoenixKitBooks.Typst.Emitter

  @mark_prefix "pkb-block:"

  @typedoc "ID of a marked piece → UUID of the outline item it belongs to."
  @type targets :: %{optional(String.t()) => String.t()}

  @doc "What a mark's link address starts with; the ID follows."
  @spec mark_prefix() :: String.t()
  def mark_prefix, do: @mark_prefix

  @doc """
  The book as Typst source for `format`, and the document's targets.

  `items` are the live outline items in reading order with their text.
  Options: `marks:` (default `false`).
  """
  @spec source(Book.t(), Format.t(), [Chapter.t()], keyword()) :: {String.t(), targets()}
  def source(%Book{} = book, %Format{kind: "pdf"} = format, items, opts \\ []) do
    settings = Formats.settings(format)

    numbers =
      items
      |> Enum.filter(&(&1.kind == "chapter"))
      |> Enum.with_index(1)
      |> Map.new(fn {item, number} -> {item.uuid, number} end)

    {parts, targets} =
      Enum.map_reduce(items, %{}, fn item, targets ->
        {source, ids} = item(item, book, numbers)
        {source, Enum.reduce(ids, targets, &Map.put(&2, &1, item.uuid))}
      end)

    source =
      [preamble(book, settings, Keyword.get(opts, :marks, false)) | parts]
      |> Enum.join("\n")

    {source, targets}
  end

  # ── The page and the look ──────────────────────────────────────────

  defp preamble(book, settings, marks) do
    {width, height} = Formats.page_size(settings)
    title = Emitter.text(Book.title_in(book, nil))

    """
    #let pkb-marks = #{marks}
    #let pkb-block(id, body) = if pkb-marks { link(#{Emitter.string(@mark_prefix)} + id, body) } else { body }
    #let pkb-title = [#{title}]

    #let pkb-break() = align(center, block(above: 1.4em, below: 1.4em, text(tracking: 0.6em)[∗∗∗]))

    #let pkb-figure(place: "inline", credit: [], caption) = {
      let width = if place == "side" { 45% } else if place == "inline" { 75% } else { 100% }
      let height = if place == "page" { 80% } else { 9em }
      let box = rect(width: width, height: height, fill: luma(238), stroke: 0.5pt + luma(170),
        align(center + horizon, text(size: 0.8em, fill: luma(110), credit)))
      let has-caption = caption != [] and caption != none
      figure(box, caption: if has-caption { caption } else { none }, numbering: none)
    }

    #let pkb-opening(id, number: none, outlined: true, title) = {
      pagebreak(weak: true)
      v(16%)
      pkb-block(id, {
        if number != none { block(below: 0.9em, text(size: 1.3em, fill: luma(90), number)) }
        heading(level: 1, outlined: outlined, title)
      })
    }

    #let pkb-front(body) = page(header: none, footer: none, body)

    #let pkb-header = context {
      let here-page = here().page()
      let openings = query(heading.where(level: 1))
      let opens = openings.any(it => it.location().page() == here-page)
      if not opens {
        let before = openings.filter(it => it.location().page() < here-page)
        set text(size: 0.8em, fill: luma(70))
        if #{settings["facing"]} and calc.even(here-page) {
          smallcaps(pkb-title)
        } else if before.len() > 0 {
          align(right, emph(before.last().body))
        }
      }
    }

    #let pkb-footer = context align(center, text(size: 0.85em, counter(page).display()))

    #set document(title: pkb-title)
    #set page(
      width: #{mm(width)}, height: #{mm(height)},
      margin: #{margins(settings)},
      header: pkb-header, footer: pkb-footer,
    )
    #set text(size: 10.5pt, lang: #{Emitter.string(language(book))})
    #set par(justify: true, leading: 0.68em, spacing: 0.68em, first-line-indent: 1.2em)
    #set heading(numbering: none)
    #show heading: set par(justify: false, first-line-indent: 0pt)
    #show heading.where(level: 1): it => block(below: 2.4em, text(size: 1.9em, weight: "regular", it.body))
    #show heading.where(level: 2): it => block(above: 1.8em, below: 0.9em, text(size: 1.25em, it.body))
    #show heading.where(level: 3): it => block(above: 1.4em, below: 0.7em, text(size: 1.05em, style: "italic", weight: "regular", it.body))
    #show list: set block(above: 0.9em, below: 0.9em)
    #show enum: set block(above: 0.9em, below: 0.9em)
    #show quote.where(block: true): set pad(x: 1.5em)
    #show quote.where(block: true): set block(above: 1.1em, below: 1.1em)
    #show raw.where(block: true): set block(above: 1.1em, below: 1.1em)
    #show raw.where(block: true): set par(justify: false)
    #show raw: set text(size: 0.85em)
    #set table(stroke: 0.4pt + luma(120), inset: 0.5em)
    #show table: set par(justify: false, first-line-indent: 0pt)
    #show figure: set block(above: 1.3em, below: 1.3em)
    #show figure.caption: set text(size: 0.88em, style: "italic")
    #set footnote.entry(indent: 0pt)
    #show outline.entry.where(level: 1): set block(above: 0.9em)
    """
  end

  defp margins(%{"margins" => false}), do: "0mm"

  defp margins(%{"facing" => true} = settings) do
    "(inside: #{mm(settings["margin_inside"])}, outside: #{mm(settings["margin_outside"])}, " <>
      "top: #{mm(settings["margin_top"])}, bottom: #{mm(settings["margin_bottom"])})"
  end

  defp margins(settings) do
    "(left: #{mm(settings["margin_inside"])}, right: #{mm(settings["margin_outside"])}, " <>
      "top: #{mm(settings["margin_top"])}, bottom: #{mm(settings["margin_bottom"])})"
  end

  # Whole micrometres as millimetres, without a float's rounding.
  defp mm(micrometres) when is_integer(micrometres) do
    "#{div(micrometres, 1000)}.#{micrometres |> rem(1000) |> Integer.to_string() |> String.pad_leading(3, "0")}mm"
  end

  defp language(%Book{language: language}) do
    case Regex.run(~r/\A[a-z]{2,3}/, String.downcase(language || "")) do
      [code] -> code
      nil -> "en"
    end
  end

  # ── Outline items ──────────────────────────────────────────────────

  # `{source, ids}`: the item's Typst source and every ID it marks.
  defp item(%Chapter{kind: "title_page"} = item, book, _numbers) do
    authors =
      book
      |> Book.contributors_in(nil)
      |> Enum.filter(&(&1.role == "author"))
      |> Enum.map_join(", ", & &1.name)

    body = """
    #v(22%)
    #align(center)[
      #text(size: 2.2em)[#{field(book, :title)}]
      #v(0.6em)
      #text(size: 1.2em, style: "italic")[#{field(book, :subtitle)}]
      #v(2.4em)
      #text(size: 1.1em)[#{Emitter.text(authors)}]
      #v(1fr)
      #{field(book, :publisher)} \\
      #{field(book, :publisher_place)}
    ]
    """

    {front(item, body), [item.uuid]}
  end

  defp item(%Chapter{kind: "copyright_page"} = item, book, _numbers) do
    year = if book.copyright_year, do: "#{book.copyright_year} ", else: ""

    lines =
      [
        "© " <> year <> field(book, :copyright_holder),
        field(book, :rights),
        field(book, :edition),
        field(book, :credits)
      ]
      |> Enum.reject(&(String.trim(&1) in ["", "©"]))
      |> Enum.join("\n\n")

    body = """
    #v(1fr)
    #set par(justify: false, first-line-indent: 0pt, spacing: 0.9em)
    #set text(size: 0.85em)
    #{lines}
    """

    {front(item, body), [item.uuid]}
  end

  defp item(%Chapter{kind: "contents"} = item, _book, _numbers) do
    source = """
    #pkb-opening(#{Emitter.string(item.uuid)}, outlined: false)[#{Emitter.text(item.title || "")}]
    #outline(title: none, depth: #{1 + (item.heading_depth || 0)})
    """

    {source, [item.uuid]}
  end

  defp item(%Chapter{kind: "gallery"} = item, _book, _numbers) do
    figures =
      item
      |> Galleries.settings()
      |> Map.get("images", [])
      |> Enum.map_join("\n\n", fn image ->
        caption = if is_map(image), do: image["caption"], else: nil
        "#pkb-figure(place: \"wide\", credit: [])[#{Emitter.text(to_string(caption || ""))}];"
      end)

    {opening(item, nil) <> figures <> "\n", [item.uuid]}
  end

  defp item(%Chapter{} = item, _book, numbers) do
    blocks = Blocks.parse(item.content || "")
    ids = for %{id: id} <- blocks, is_binary(id), do: id
    {opening(item, numbers[item.uuid]) <> Emitter.chapter(blocks), [item.uuid | ids]}
  end

  defp opening(item, number) do
    number = if number, do: "number: [#{number}], ", else: ""

    "#pkb-opening(#{Emitter.string(item.uuid)}, #{number}outlined: #{Chapter.included?(item)})" <>
      "[#{Emitter.text(item.title || "")}]\n\n"
  end

  defp front(item, body) do
    "#pkb-front(pkb-block(#{Emitter.string(item.uuid)})[\n#{body}])\n"
  end

  defp field(book, name), do: Emitter.text(Book.text_in(book, name, nil) || "")
end
