defmodule PhoenixKitBooks.Typst.Document do
  @moduledoc """
  A whole book as one Typst document, for one PDF format.

  `source/4` takes the book, the PDF format and the outline items with their
  text, and answers the Typst source and its **targets**: a map from every ID
  the document marks to the outline item it belongs to. An ID is a block's,
  or an outline item's own UUID for that item's opening.

  The document has three parts:

    1. the page, from the format's settings: size, margins, facing pages;
    2. the book's look: its page templates (`PhoenixKitBooks.Layout`), which
       say what stands in the header and footer of a page, and its text
       styles (`PhoenixKitBooks.Styles`), whose names this module turns into
       type, paragraphs and chapter openings;
    3. the outline in reading order. A written item is its opening and its
       text (`PhoenixKitBooks.Typst.Emitter`); a title page, a copyright page
       and the contents are made from the book's properties and outline.

  With `marks: true` every marked piece is wrapped in a link whose address is
  `mark_prefix/0` and the ID. Typst draws a link as a rectangle over what it
  covers, which is how `PhoenixKitBooks.Pages` learns where each block stands
  on a page. A document for print is made without marks.

  Bleed is not drawn: the page is the trimmed page. A figure placed `side`
  is set narrow and centred: text does not run around it.
  """

  alias PhoenixKitBooks.{Blocks, Formats, Galleries, Layout, Styles}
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

  Options:

    * `:marks` - mark every block (default `false`)
    * `:images` - a map from an image file's UUID to the name the typesetter
      can read it under. A figure or gallery image whose file is not in it is
      drawn as a grey box.
  """
  @spec source(Book.t(), Format.t(), [Chapter.t()], keyword()) :: {String.t(), targets()}
  def source(%Book{} = book, %Format{kind: "pdf"} = format, items, opts \\ []) do
    settings = Formats.settings(format)

    numbers =
      items
      |> Enum.filter(&(&1.kind == "chapter"))
      |> Enum.with_index(1)
      |> Map.new(fn {item, number} -> {item.uuid, number} end)

    images = Keyword.get(opts, :images, %{})

    {parts, targets} =
      Enum.map_reduce(items, %{}, fn item, targets ->
        {source, ids} = item(item, book, numbers, images)
        {source, Enum.reduce(ids, targets, &Map.put(&2, &1, item.uuid))}
      end)

    source =
      [preamble(book, settings, Keyword.get(opts, :marks, false)) | parts]
      |> Enum.join("\n")

    {source, targets}
  end

  # ── The page and the look ──────────────────────────────────────────

  defp preamble(book, settings, marks) do
    styles = Styles.read(book)
    {width, height} = Formats.page_size(settings)
    title = Emitter.text(Book.title_in(book, nil))

    """
    #let pkb-marks = #{marks}
    #let pkb-block(id, body) = if pkb-marks { link(#{Emitter.string(@mark_prefix)} + id, body) } else { body }
    #let pkb-title = [#{title}]
    #let pkb-author = [#{Emitter.text(authors(book))}]

    #let pkb-break() = align(center, block(above: 1.4em, below: 1.4em, text(tracking: 0.6em)[∗∗∗]))

    #let pkb-missing(width, height) = rect(width: width, height: height, fill: luma(238), stroke: 0.5pt + luma(170))

    #let pkb-caption(caption, credit) = {
      let parts = ()
      if caption != [] and caption != none { parts.push(caption) }
      if credit != [] and credit != none { parts.push(text(size: 0.9em, style: "normal", fill: luma(90), credit)) }
      if parts.len() == 0 { none } else { parts.join(h(0.6em)) }
    }

    #let pkb-figure(file: none, place: "inline", credit: [], caption) = {
      let width = if place == "side" { 45% } else if place == "inline" { 75% } else { 100% }
      let picture = if file == none {
        pkb-missing(width, if place == "page" { 80% } else { 9em })
      } else if place == "page" {
        image(file, width: 100%, height: 80%, fit: "contain")
      } else {
        image(file, width: width)
      }
      figure(picture, caption: pkb-caption(caption, credit), numbering: none)
    }

    #let pkb-gallery(layout: "single", fit: "contain", ..items) = {
      let (columns, height) = if layout == "side" { (2, 55%) } else if layout == "grid" { (2, 32%) } else if layout == "stacked" { (1, 34%) } else { (1, 70%) }
      grid(columns: (1fr,) * columns, gutter: 1em, ..items.pos().map(item => {
        let picture = if item.file == none { pkb-missing(100%, height) } else { image(item.file, width: 100%, height: height, fit: fit) }
        figure(picture, caption: pkb-caption(item.caption, item.credit), numbering: none)
      }))
    }

    #let pkb-opening(id, number: none, outlined: true, title) = {
      pagebreak(weak: true#{if opening_right?(settings, styles), do: ~s|, to: "odd"|, else: ""})
      v(#{sink(styles)})
      pkb-block(id, align(#{styles["opening_align"]}, {
        if number != none and #{styles["opening_number"]} { block(below: 0.9em, text(size: 1.3em, fill: luma(90), number)) }
        heading(level: 1, outlined: outlined, title)
      }))
    }

    #let pkb-front(body) = page(header: none, footer: none, body)

    #let pkb-masters = #{masters(Layout.read(book))}

    #let pkb-furniture(area) = context {
      let here-page = here().page()
      let openings = query(heading.where(level: 1))
      let opens = openings.any(it => it.location().page() == here-page)
      let before = openings.filter(it => it.location().page() <= here-page)
      let chapter = if before.len() > 0 { before.last().body } else { [] }
      let side = if #{settings["facing"]} and calc.even(here-page) { "verso" } else { "recto" }
      let slots = pkb-masters.at(if opens { "opening" } else { "body" }).at(area).at(side)
      set text(size: if area == "header" { 0.8em } else { 0.85em }, fill: if area == "header" { luma(70) } else { black })
      grid(columns: (1fr, auto, 1fr), column-gutter: 1em, align: (left, center, right), ..slots.map(slot => slot(chapter)))
    }

    #set document(title: pkb-title)
    #set page(
      width: #{mm(width)}, height: #{mm(height)},
      margin: #{margins(settings)},
      header: pkb-furniture("header"), footer: pkb-furniture("footer"),
    )
    #set text(font: #{Emitter.string(styles["font"])}, size: #{styles["size"]}pt, lang: #{Emitter.string(language(book))}, hyphenate: #{styles["hyphenate"]})
    #set par(justify: #{styles["align"] == "justify"}, leading: #{leading(styles)}, #{paragraphs(styles)})
    #set heading(numbering: none)
    #show heading: set par(justify: false, first-line-indent: 0pt)
    #{heading_font(styles)}
    #show heading.where(level: 1): it => block(below: 2.4em, text(size: #{opening_title(styles)}, weight: "regular", it.body))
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

  # What a style's name comes to on a typeset page.
  defp leading(%{"leading" => "tight"}), do: "0.58em"
  defp leading(%{"leading" => "loose"}), do: "0.8em"
  defp leading(_styles), do: "0.68em"

  # A paragraph is told from the one before it by an indent, with no more
  # space between them than between two lines, or by a space and no indent.
  defp paragraphs(%{"paragraphs" => "space"}), do: "spacing: 1.1em, first-line-indent: 0pt"
  defp paragraphs(styles), do: "spacing: #{leading(styles)}, first-line-indent: 1.2em"

  defp heading_font(%{"heading_font" => "same"}), do: ""

  defp heading_font(%{"heading_font" => font}),
    do: "#show heading: set text(font: #{Emitter.string(font)})"

  defp opening_title(%{"opening_title" => "small"}), do: "1.5em"
  defp opening_title(%{"opening_title" => "large"}), do: "2.4em"
  defp opening_title(_styles), do: "1.9em"

  defp sink(%{"opening_sink" => "none"}), do: "0pt"
  defp sink(%{"opening_sink" => "large"}), do: "30%"
  defp sink(_styles), do: "16%"

  # Only a book whose pages face has right-hand pages to open on.
  defp opening_right?(settings, styles),
    do: settings["facing"] == true and styles["opening_page"] == "right"

  # The templates as a Typst dictionary: master → area → side → three
  # functions from the current item's title to what the slot shows.
  defp masters(%{"masters" => masters}) do
    side = fn slots -> "(" <> Enum.map_join(Layout.slots(), ", ", &slot(slots[&1])) <> ",)" end
    area = &dictionary(&1, side)
    master = &dictionary(&1, area)
    dictionary(masters, master)
  end

  defp dictionary(map, value) do
    "(" <> Enum.map_join(map, ", ", fn {key, inner} -> "#{key}: #{value.(inner)}" end) <> ")"
  end

  defp slot(%{"kind" => "page"}), do: "(chapter) => counter(page).display()"
  defp slot(%{"kind" => "title"}), do: "(chapter) => smallcaps(pkb-title)"
  defp slot(%{"kind" => "chapter"}), do: "(chapter) => emph(chapter)"
  defp slot(%{"kind" => "author"}), do: "(chapter) => pkb-author"
  defp slot(%{"kind" => "text", "text" => text}), do: "(chapter) => [#{Emitter.text(text)}]"
  defp slot(_slot), do: "(chapter) => []"

  defp authors(book) do
    book
    |> Book.contributors_in(nil)
    |> Enum.filter(&(&1.role == "author"))
    |> Enum.map_join(", ", & &1.name)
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
  defp item(%Chapter{kind: "title_page"} = item, book, _numbers, _images) do
    body = """
    #v(22%)
    #align(center)[
      #text(size: 2.2em)[#{field(book, :title)}]
      #v(0.6em)
      #text(size: 1.2em, style: "italic")[#{field(book, :subtitle)}]
      #v(2.4em)
      #text(size: 1.1em)[#{Emitter.text(authors(book))}]
      #v(1fr)
      #{field(book, :publisher)} \\
      #{field(book, :publisher_place)}
    ]
    """

    {front(item, body), [item.uuid]}
  end

  defp item(%Chapter{kind: "copyright_page"} = item, book, _numbers, _images) do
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

  defp item(%Chapter{kind: "contents"} = item, _book, _numbers, _images) do
    source = """
    #pkb-opening(#{Emitter.string(item.uuid)}, outlined: false)[#{Emitter.text(item.title || "")}]
    #outline(title: none, depth: #{1 + (item.heading_depth || 0)})
    """

    {source, [item.uuid]}
  end

  # A gallery's pages follow its opening, each as the gallery's layout
  # arranges it. An image is the book's file when the document can read it.
  defp item(%Chapter{kind: "gallery"} = item, _book, _numbers, images) do
    gallery = Galleries.settings(item)
    fit = if gallery["fit"] == "cover", do: "cover", else: "contain"

    pages =
      gallery
      |> Galleries.pages()
      |> Enum.map_join("\n#pagebreak(weak: true)\n", fn page ->
        items = Enum.map_join(page, ", ", &plate(&1, images, gallery["captions"]))

        "#pkb-block(#{Emitter.string(item.uuid)}, pkb-gallery(layout: " <>
          "#{Emitter.string(gallery["layout"])}, fit: #{Emitter.string(fit)}, #{items}))"
      end)

    {opening(item, nil) <> pages <> "\n", [item.uuid]}
  end

  defp item(%Chapter{} = item, _book, numbers, images) do
    blocks = Blocks.parse(item.content || "")
    ids = for %{id: id} <- blocks, is_binary(id), do: id
    text = Emitter.chapter(blocks, images: images)
    {opening(item, numbers[item.uuid]) <> text, [item.uuid | ids]}
  end

  defp plate(image, images, captions) when is_map(image) do
    file =
      case Map.get(images, image["file"]) do
        name when is_binary(name) -> Emitter.string(name)
        _ -> "none"
      end

    text = fn key ->
      if captions, do: Emitter.text(to_string(image[key] || "")), else: ""
    end

    "(file: #{file}, caption: [#{text.("caption")}], credit: [#{text.("credit")}])"
  end

  defp plate(_image, _images, _captions), do: "(file: none, caption: [], credit: [])"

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
