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
  @image_prefix "pkb-image:"
  @edges ~w(inside outside top bottom)

  @typedoc "ID of a marked piece → UUID of the outline item it belongs to."
  @type targets :: %{optional(String.t()) => String.t()}

  @doc "What a mark's link address starts with; the ID follows."
  @spec mark_prefix() :: String.t()
  def mark_prefix, do: @mark_prefix

  @doc "What the link around a probed image starts with; the file's name in the document follows."
  @spec image_prefix() :: String.t()
  def image_prefix, do: @image_prefix

  @doc """
  The book as Typst source for `format`, and the document's targets.

  `items` are the live outline items in reading order with their text.

  Options:

    * `:marks` - mark every block (default `false`)
    * `:bleed` - add the format's bleed to the page (default `false`): the
      page grows past the trimmed edge on each side that has one, the text
      stays where it stands on the trimmed page, and a full-page gallery
      runs to the larger page's edge. A page shown on screen is the trimmed
      page, a file for a printer the larger one.
    * `:probes` - wrap every image in a link whose address is
      `image_prefix/0` and the image's name, for the size it is drawn at to
      be read from the page (default `false`)
    * `:images` - a map from an image file's UUID to the name the typesetter
      can read it under. A figure or gallery image whose file is not in it is
      drawn as a grey box.

  A format for a printer (`"print"`) is set without what a printer's checks
  refuse: no bookmarks, no links (the contents and the footnotes keep their
  numbers and lose the links under them) and nothing transparent. Marks are
  links too, and stay.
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
      [
        preamble(book, bled(settings, opts), Map.new(Keyword.take(opts, [:marks, :probes])))
        | parts
      ]
      |> Enum.join("\n")

    {source, targets}
  end

  # The settings with the bleed the document is made with: the format's, or
  # none.
  defp bled(settings, opts) do
    if Keyword.get(opts, :bleed, false) do
      settings
    else
      Map.merge(settings, Map.new(@edges, &{"bleed_" <> &1, 0}))
    end
  end

  # ── The page and the look ──────────────────────────────────────────

  defp preamble(book, settings, opts) do
    marks = Map.get(opts, :marks, false)
    probes = Map.get(opts, :probes, false)
    styles = Styles.read(book)
    {width, height} = Formats.page_size(settings)
    bleed = Map.new(@edges, &{&1, settings["bleed_" <> &1]})
    title = Emitter.text(Book.title_in(book, nil))

    """
    #let pkb-marks = #{marks}
    #let pkb-block(id, body) = if pkb-marks { link(#{Emitter.string(@mark_prefix)} + id, body) } else { body }
    #let pkb-seen(file, body) = if #{probes} { link(#{Emitter.string(@image_prefix)} + file, body) } else { body }
    #let pkb-title = [#{title}]
    #let pkb-author = [#{Emitter.text(authors(book))}]

    #let pkb-break() = align(center, block(above: 1.4em, below: 1.4em, text(tracking: 0.6em)[∗∗∗]))

    #let pkb-missing(width, height) = rect(width: width, height: height, fill: luma(238), stroke: 0.5pt + luma(170))

    #let pkb-caption(caption, credit, line: false, faint: luma(90)) = {
      let parts = ()
      if caption != [] and caption != none { parts.push(caption) }
      if credit != [] and credit != none { parts.push(text(size: 0.9em, style: "normal", fill: faint, credit)) }
      if parts.len() == 0 { none } else { parts.join(if line { linebreak() } else { h(0.6em) }) }
    }

    #let pkb-figure(file: none, place: "inline", credit: [], caption) = {
      let width = if place == "side" { 45% } else if place == "inline" { 75% } else { 100% }
      let picture = if file == none {
        pkb-missing(width, if place == "page" { 80% } else { 9em })
      } else if place == "page" {
        pkb-seen(file, image(file, width: 100%, height: 80%, fit: "contain"))
      } else {
        pkb-seen(file, image(file, width: width))
      }
      figure(picture, caption: pkb-caption(caption, credit), numbering: none)
    }

    // An image that fills its cell runs into the bleed its cell has; one
    // that is fitted stays on the trimmed page, as a caption over it does.
    #let pkb-plate(item, fit, note, bleed: (:)) = if bleed != (:) and fit != "cover" {
      pad(..bleed, pkb-plate(item, fit, note))
    } else { layout(size => {
      set par(justify: false, first-line-indent: 0pt)
      let over = note.place == "over"
      let across = if note.align == auto { item.at.x } else { note.align }
      let caption = pkb-caption(item.caption, item.credit, line: note.line, faint: if over { luma(215) } else { luma(90) })
      let words = if caption == none { none } else { text(size: note.size, style: note.style, caption) }
      // A caption is as wide as its image, and the image as tall as the
      // caption leaves it: the width is found for a caption across the
      // whole cell, then the caption is set to that width.
      let label-of(width) = if words == none or over { none } else {
        block(width: width, inset: if note.place == "above" { (bottom: 0.6em) } else { (top: 0.6em) }, align(across, words))
      }
      let left-by(label) = size.height - if label == none { 0pt } else { measure(label).height }
      let natural = if item.file == none { none } else { measure(image(item.file)) }
      let fitted(room) = if natural == none or fit == "cover" { (size.width, room) } else {
        let scale = calc.min(size.width / natural.width, room / natural.height)
        (natural.width * scale, natural.height * scale)
      }
      let label = label-of(fitted(left-by(label-of(size.width))).at(0))
      let (wide, high) = fitted(left-by(label))
      let picture = if natural == none {
        pkb-missing(wide, high)
      } else if fit == "cover" {
        let scale = calc.max(wide / natural.width, high / natural.height)
        box(width: wide, height: high, clip: true, place(item.at, pkb-seen(item.file, image(item.file, width: natural.width * scale, height: natural.height * scale))))
      } else {
        pkb-seen(item.file, image(item.file, width: wide, height: high))
      }
      let picture = if words == none or not over { picture } else {
        box(width: wide, height: high, clip: true, {
          place(top + left, picture)
          let inset = (left: 0.5em, right: 0.5em, top: 0.5em, bottom: 0.5em)
          for (side, more) in bleed { inset.insert(side, 0.5em + more) }
          place(bottom + left, block(width: wide, fill: #{band(settings)}, inset: inset, align(across, text(fill: white, words))))
        })
      }
      let parts = if label == none { (picture,) } else if note.place == "above" { (label, picture) } else { (picture, label) }
      block(width: size.width, height: size.height, align(item.at.y, grid(columns: (size.width,), align: item.at.x, ..parts)))
    }) }

    #let pkb-gallery(layout: "single", fit: "contain", width: 100%, height: 70%, at: center + top, gap: 1em, note: (place: "below", align: auto, size: 0.88em, style: "italic", line: false), ..items) = {
      let (columns, rows) = if layout == "side" { (2, 1) } else if layout == "grid" { (2, 2) } else if layout == "stacked" { (1, 2) } else { (1, 1) }
      block(width: 100%, height: 1fr, align(at, block(width: width, height: height, grid(
        columns: (1fr,) * columns, rows: (1fr,) * rows, gutter: gap,
        ..items.pos().map(item => pkb-plate(item, fit, note))
      ))))
    }

    // Turning to a right-hand page may leave a blank page behind. A mark
    // stands on the page before the turn and one on the page after it: a
    // page between the two is that blank page, and gets no header or footer.
    #let pkb-turn() = #{turn(settings, styles)}

    #let pkb-opening(id, number: none, outlined: true, title) = {
      pkb-turn()
      v(#{sink(styles)})
      pkb-block(id, align(#{styles["opening_align"]}, {
        if number != none and #{styles["opening_number"]} { block(below: 0.9em, text(size: 1.3em, fill: luma(90), number)) }
        heading(level: 1, outlined: outlined, title)
      }))
    }

    #let pkb-unseen(outlined: true, title) = place(hide(heading(level: 1, outlined: outlined, title)))

    #let pkb-opening-unseen(outlined: true, title) = {
      pkb-turn()
      pkb-unseen(outlined: outlined, title)
    }

    #let pkb-full-page(body) = page(margin: 0pt, header: none, footer: none, body)

    // A full page's images, cut on the trimmed page: a cell at the page's
    // edge is larger by that edge's bleed, so the cuts between the images
    // stay where they are without one.
    #let pkb-bleed = (inside: #{mm(bleed["inside"])}, outside: #{mm(bleed["outside"])}, top: #{mm(bleed["top"])}, bottom: #{mm(bleed["bottom"])})
    #let pkb-full-gallery(layout: "single", fit: "contain", note: (:), ..items) = context {
      let (columns, rows) = if layout == "side" { (2, 1) } else if layout == "grid" { (2, 2) } else if layout == "stacked" { (1, 2) } else { (1, 1) }
      let verso = #{settings["facing"] == true} and calc.even(here().page())
      let left = if verso { pkb-bleed.outside } else { pkb-bleed.inside }
      let right = if verso { pkb-bleed.inside } else { pkb-bleed.outside }
      let edges(count, first, last) = range(count).map(i => (if i == 0 { first } else { 0pt }, if i == count - 1 { last } else { 0pt }))
      let across = edges(columns, left, right)
      let down = edges(rows, pkb-bleed.top, pkb-bleed.bottom)
      block(width: 100%, height: 1fr, grid(
        columns: across.map(((a, b)) => #{mm(width)} / columns + a + b),
        rows: down.map(((a, b)) => #{mm(height)} / rows + a + b),
        ..items.pos().enumerate().map(((i, item)) => {
          let (l, r) = across.at(calc.rem(i, columns))
          let (t, b) = down.at(calc.rem(calc.quo(i, columns), rows))
          pkb-plate(item, fit, note, bleed: (left: l, right: r, top: t, bottom: b))
        })
      ))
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
      let turned = query(<pkb-turn-to>).map(it => it.location().page())
      let blank = query(<pkb-turn-from>).map(it => it.location().page()).zip(turned).any(((from, to)) => from < here-page and here-page < to)
      set text(size: if area == "header" { 0.8em } else { 0.85em }, fill: if area == "header" { luma(70) } else { black })
      if not blank { grid(columns: (1fr, auto, 1fr), column-gutter: 1em, align: (left, center, right), ..slots.map(slot => slot(chapter))) }
    }

    #set document(title: pkb-title)
    #set page(
      width: #{mm(width + bleed["inside"] + bleed["outside"])}, height: #{mm(height + bleed["top"] + bleed["bottom"])},
      margin: #{margins(settings)},#{furniture_room(bleed)}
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
    #{flat(settings)}
    """
  end

  # A caption over its image stands on a dark band: one the image shows
  # through, or a solid one where nothing may be transparent.
  defp band(%{"print" => true}), do: "luma(30)"
  defp band(_settings), do: "rgb(0, 0, 0, 165)"

  # What a file for a printer is set without, and with: no line thinner
  # than a press holds. A link gives way to its text,
  # but for a mark. A contents entry is set again without the link Typst
  # puts under it. A footnote's own mark cannot be had without its link, so
  # it stands unseen and without width, and a plain number is set after it;
  # the note below gets its number the same way.
  defp flat(%{"print" => true}) do
    """
    #set heading(bookmarked: false)
    #show link: it => if type(it.dest) == str and (it.dest.starts-with(#{Emitter.string(@mark_prefix)}) or it.dest.starts-with(#{Emitter.string(@image_prefix)})) { it } else { it.body }
    #set table(stroke: 0.75pt + luma(120))
    #set footnote.entry(separator: line(length: 30% + 0pt, stroke: 0.75pt))
    #show outline.entry: it => block(it.indented(it.prefix(), it.inner()))
    #show footnote.entry: it => { super(numbering("1", ..counter(footnote).at(it.note.location()))); h(0.05em); it.note.body }
    #show footnote: it => { box(width: 0pt, hide(it)); context super(numbering("1", ..counter(footnote).get())) }
    """
  end

  defp flat(_settings), do: ""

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
  defp turn(settings, styles) do
    if opening_right?(settings, styles) do
      ~s|{ [#metadata(none)<pkb-turn-from>]; pagebreak(weak: true, to: "odd"); [#metadata(none)<pkb-turn-to>] }|
    else
      "pagebreak(weak: true)"
    end
  end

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

  # A page's margins are the format's, each wider by the bleed on its side:
  # the text stands where it does on the trimmed page.
  defp margins(settings) do
    edge = fn name ->
      margin = if settings["margins"] == false, do: 0, else: settings["margin_" <> name]
      mm(margin + settings["bleed_" <> name])
    end

    {inside, outside} =
      if settings["facing"] == true, do: {"inside", "outside"}, else: {"left", "right"}

    if settings["margins"] == false and Enum.all?(@edges, &(settings["bleed_" <> &1] == 0)) do
      "0mm"
    else
      "(#{inside}: #{edge.("inside")}, #{outside}: #{edge.("outside")}, " <>
        "top: #{edge.("top")}, bottom: #{edge.("bottom")})"
    end
  end

  # Typst stands a header and a footer off the text by a share of the margin
  # they are in. A margin made wider by the bleed would move them, so the
  # bleed's share is taken back.
  defp furniture_room(%{"top" => 0, "bottom" => 0}), do: ""

  defp furniture_room(%{"top" => top, "bottom" => bottom}) do
    "\n  header-ascent: 30% - #{mm(div(top * 3, 10))}, footer-descent: 30% - #{mm(div(bottom * 3, 10))},"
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
  # arranges it. The images stand in a frame: a share of what the page has
  # left (all of it but the title, on the first), placed where the gallery
  # says; the frame is cut into the layout's cells, and each image fits its
  # cell or fills it, held to the side its own alignment names. An image is
  # the book's file when the document can read it.
  # A gallery that does not show its title opens with the heading unseen and
  # out of the flow: the contents, the running header and the page's
  # template still find it, and the first images start at the top.
  #
  # A full-page gallery gives each of its pages no margin, header or footer:
  # the frame is the page, the images touch, and the unseen heading stands
  # on the first. Its pages are still counted. Without an image it has no
  # page to fill, and opens as any other gallery.
  defp item(%Chapter{kind: "gallery"} = item, _book, _numbers, images) do
    gallery = item |> Galleries.settings() |> Galleries.drawn()
    fit = if gallery["fit"] == "cover", do: "cover", else: "contain"

    pages =
      gallery
      |> Galleries.pages()
      |> Enum.map(fn page ->
        items = Enum.map_join(page, ", ", &plate(&1, images, gallery))

        {call, frame} =
          if gallery["full_page"],
            do: {"pkb-full-gallery", ""},
            else: {"pkb-gallery", frame(gallery) <> ", "}

        "pkb-block(#{Emitter.string(item.uuid)}, #{call}(layout: " <>
          "#{Emitter.string(gallery["layout"])}, fit: #{Emitter.string(fit)}, #{frame}#{note(gallery)}, #{items}))"
      end)

    {gallery_pages(item, gallery, pages), [item.uuid]}
  end

  defp item(%Chapter{} = item, _book, numbers, images) do
    blocks = Blocks.parse(item.content || "")
    ids = for %{id: id} <- blocks, is_binary(id), do: id
    text = Emitter.chapter(blocks, images: images)
    {opening(item, numbers[item.uuid]) <> text, [item.uuid | ids]}
  end

  # A caption and a credit are each shown when the gallery shows them.
  defp plate(image, images, gallery) when is_map(image) do
    file =
      case Map.get(images, image["file"]) do
        name when is_binary(name) -> Emitter.string(name)
        _ -> "none"
      end

    text = fn key, shown ->
      if gallery[shown], do: Emitter.text(to_string(image[key] || "")), else: ""
    end

    "(file: #{file}, at: #{held(image["position"])}, caption: [#{text.("caption", "captions")}], " <>
      "credit: [#{text.("credit", "credits")}])"
  end

  defp plate(_image, _images, _gallery),
    do: "(file: none, at: center + horizon, caption: [], credit: [])"

  # How a gallery's captions are set, from its named choices.
  defp note(gallery) do
    "note: (place: #{Emitter.string(caption_place(gallery["caption_place"]))}, " <>
      "align: #{caption_align(gallery["caption_align"])}, " <>
      "size: #{caption_size(gallery["caption_size"])}, " <>
      "style: #{Emitter.string(caption_style(gallery["caption_style"]))}, " <>
      "line: #{gallery["credit_line"] == true})"
  end

  defp caption_place(place) when place in ~w(above over), do: place
  defp caption_place(_below), do: "below"

  # `auto` is the side the image is held to.
  defp caption_align(side) when side in ~w(left center right), do: side
  defp caption_align(_image), do: "auto"

  defp caption_size("small"), do: "0.76em"
  defp caption_size("large"), do: "1em"
  defp caption_size(_medium), do: "0.88em"

  defp caption_style("regular"), do: "normal"
  defp caption_style(_italic), do: "italic"

  # The frame's share of the page and where it stands, from the gallery's
  # named choices.
  defp frame(gallery) do
    "width: #{share(gallery["width"])}, height: #{share(gallery["height"])}, " <>
      "at: #{across(gallery["horizontal"])} + #{down(gallery["vertical"])}"
  end

  defp share("small"), do: "50%"
  defp share("medium"), do: "70%"
  defp share("large"), do: "85%"
  defp share(_full), do: "100%"

  defp across("left"), do: "left"
  defp across("right"), do: "right"
  defp across(_center), do: "center"

  defp down("center"), do: "horizon"
  defp down("bottom"), do: "bottom"
  defp down(_top), do: "top"

  # The side of its cell an image is held to: where a smaller image stands,
  # and which part of a larger one is kept.
  defp held("top"), do: "center + top"
  defp held("bottom"), do: "center + bottom"
  defp held("left"), do: "left + horizon"
  defp held("right"), do: "right + horizon"
  defp held(_center), do: "center + horizon"

  defp opening(item, number) do
    number = if number, do: "number: [#{number}], ", else: ""

    "#pkb-opening(#{Emitter.string(item.uuid)}, #{number}outlined: #{Chapter.included?(item)})" <>
      "[#{Emitter.text(item.title || "")}]\n\n"
  end

  defp gallery_pages(item, %{"full_page" => true}, [first | rest]) do
    heading =
      "pkb-unseen(outlined: #{Chapter.included?(item)})[#{Emitter.text(item.title || "")}]"

    ["#pkb-turn()", "#pkb-full-page({ #{heading}; #{first} })"]
    |> Enum.concat(Enum.map(rest, &"#pkb-full-page(#{&1})"))
    |> Enum.join("\n")
    |> Kernel.<>("\n")
  end

  defp gallery_pages(item, gallery, pages) do
    opening = if gallery["title"], do: opening(item, nil), else: unseen_opening(item)
    opening <> Enum.map_join(pages, "\n#pagebreak(weak: true)\n", &("#" <> &1)) <> "\n"
  end

  defp unseen_opening(item) do
    "#pkb-opening-unseen(outlined: #{Chapter.included?(item)})" <>
      "[#{Emitter.text(item.title || "")}]\n\n"
  end

  defp front(item, body) do
    "#pkb-front(pkb-block(#{Emitter.string(item.uuid)})[\n#{body}])\n"
  end

  defp field(book, name), do: Emitter.text(Book.text_in(book, name, nil) || "")
end
