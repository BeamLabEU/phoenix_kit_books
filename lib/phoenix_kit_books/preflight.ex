defmodule PhoenixKitBooks.Preflight do
  @moduledoc """
  A check of a book against what a printer takes, before the file is sent.

  A PDF format names its printer (`"printer"`) and paper (`"paper"`);
  `check/2` typesets the book for it and answers what the printer would
  refuse or question. `findings/2` is the rules alone, over the format's
  settings and the facts read from the pages, so they are tested without a
  book.

  A finding is a map: `:level` (`:error` for what the printer's own rules
  refuse, `:warning` for what may print badly), `:check` (its name) and the
  numbers it is about. Lengths are micrometres. The page that shows a
  finding puts it into words.

  ## Amazon KDP paperback (`"kdp"`)

  The numbers are KDP's, from its help pages "Set Trim Size, Bleed, and
  Margins" and "Paperback Manuscript Guidelines", read 2026-12-09:

    * trim 4–8.5 in wide and 6–11.69 in high;
    * 24 pages at least (72 for standard colour) and, by paper and width, at
      most 828 down to 550;
    * the inside margin by the number of pages, 0.375 in up to 150 pages and
      0.875 in past 700; the others 0.25 in, 0.375 in with bleed;
    * bleed of 0.125 in at the top, the bottom and the outside, none inside;
    * images of 300 pixels to the inch, text of 7 pt and more;
    * no bookmarks, annotations or transparency: a format for a printer;
    * a cover with artwork, its images of 300 pixels to the inch, and one
      image drawn for the spine the book has (see `PhoenixKitBooks.Covers`).

  KDP also refuses "excessive blank pages" and names no number. A book made
  here has at most one between two items, so they are not counted.
  """

  alias PhoenixKitBooks.{
    Chapters,
    Covers,
    Figures,
    Formats,
    Galleries,
    Pages,
    Styles,
    Typesetter
  }

  alias PhoenixKitBooks.Schemas.{Book, Format}

  @type finding :: %{required(:level) => :error | :warning, required(:check) => atom()}
  @type report :: %{printer: String.t(), pages: non_neg_integer(), findings: [finding()]}

  # One inch in micrometres.
  @inch 25_400

  @trim_width 101_600..215_900
  @trim_height 152_400..296_926
  # A page typed in millimetres is not a whole number of them in inches.
  @slack 100

  @gutters [{150, 9_525}, {300, 12_700}, {500, 15_875}, {700, 19_050}, {828, 22_225}]
  @margin 6_350
  @margin_with_bleed 9_525
  @bleed 3_175
  @bleed_slack 75

  @ppi 300
  # What a fold may move by: 0.0625 in.
  @spine_slack 1_588
  @text 7.0
  @print_variants ~w(original large medium)

  @doc "The printers a format may name, `none` among them."
  @spec printers() :: [String.t()]
  def printers, do: Formats.choices("pdf", "printer")

  @doc """
  Typesets the book for `format` and checks it against the format's printer.
  The caller has fetched the book with the reader's scope.
  `{:error, :no_printer}` for a format that names none.
  """
  @spec check(Book.t(), Format.t()) ::
          {:ok, report()} | {:error, :no_printer | Typesetter.error()}
  def check(%Book{} = book, %Format{kind: "pdf"} = format) do
    settings = Formats.settings(format)

    with true <- settings["printer"] != "none" || {:error, :no_printer},
         {:ok, survey} <- Pages.survey(book, format) do
      facts = Map.put(facts(book, survey), :cover, cover_facts(book, settings, survey.count))

      {:ok,
       %{printer: settings["printer"], pages: survey.count, findings: findings(settings, facts)}}
    end
  end

  # What the rules ask about the book, beside the format's settings.
  defp facts(book, survey) do
    items = Chapters.read_outline(book)
    files = items |> Pages.image_files() |> Enum.uniq()
    sizes = Galleries.image_sizes(book, files, @print_variants)

    images =
      for %{file: file, width: width, height: height} = image <- survey.images,
          {pixels_wide, pixels_high} <- [Map.get(sizes, file) || :unknown],
          width > 0 and height > 0 do
        # A fitted image fills one side of its box: the side that is filled
        # is the one with more pixels to the inch.
        ppi = max(pixels_wide / (width / 72), pixels_high / (height / 72))
        %{file: file, page: image.page, ppi: round(ppi)}
      end

    galleries = for %{kind: "gallery"} = item <- items, do: Galleries.settings(item)
    texts = for %{content: content} <- items, is_binary(content), do: content

    %{
      pages: survey.count,
      images: images,
      missing: Enum.count(files, &(not is_map_key(sizes, &1))),
      full_page: Enum.any?(galleries, &(&1["full_page"] == true and Galleries.pages(&1) != [])),
      texts: small_texts(Styles.read(book), galleries, texts)
    }
  end

  # The book's cover, for this format's page and the pages it has.
  defp cover_facts(book, settings, pages) do
    cover = Covers.read(book)
    geometry = Covers.geometry(settings, pages)

    drawn =
      case Covers.image_sizes(book, cover) do
        %{"wrap" => size} -> Covers.drawn_spine(geometry, size)
        _ -> nil
      end

    %{
      artwork: Covers.artwork?(cover),
      resolutions: Covers.resolutions(book, cover, geometry),
      spine: geometry.spine,
      bleed: geometry.bleed,
      drawn: drawn,
      pages: geometry.pages
    }
  end

  # The kinds of small text the book has, each with its size in points, as
  # `Typst.Document` sets them.
  defp small_texts(styles, galleries, texts) do
    {base, _} = Float.parse(styles["size"])
    caption = %{"small" => 0.76, "medium" => 0.88, "large" => 1.0}
    figures? = Enum.any?(texts, &(Figures.files(&1) != []))

    gallery =
      for g <- galleries, g["images"] != [], g["captions"] or g["credits"] do
        size = Map.get(caption, g["caption_size"], 0.88)
        if g["credits"], do: size * 0.9, else: size
      end

    [
      {:header, 0.8},
      {:footer, 0.85},
      Enum.any?(texts, &String.contains?(&1, "[^")) && {:footnote, 0.85},
      figures? && {:caption, 0.88 * 0.9},
      gallery != [] && {:caption, Enum.min(gallery)}
    ]
    |> Enum.filter(& &1)
    |> Enum.map(fn {what, share} -> {what, Float.round(base * share, 1)} end)
  end

  @doc """
  What the format's printer refuses or questions, errors first. `facts` are
  the book's: `:pages`, `:images`
  (each `%{file:, page:, ppi:}`), `:missing` (images that cannot be read),
  `:full_page` (whether a gallery fills its pages), `:texts` (each
  `{what, points}`) and, when the cover is checked too, `:cover`:
  `:artwork` (whether it has any), `:resolutions` (pixels to the inch by
  place), `:spine` and `:bleed`, `:drawn` (the spine one image was drawn
  for, or `nil`) and `:pages`.
  """
  @spec findings(map(), map()) :: [finding()]
  def findings(%{"printer" => "kdp"} = settings, facts) do
    [
      trim(settings),
      page_count(settings, facts),
      margins(settings, facts),
      bleed(settings, facts),
      file(settings, facts),
      images(facts),
      texts(facts),
      cover(Map.get(facts, :cover))
    ]
    |> List.flatten()
    |> Enum.sort_by(&(&1.level != :error))
  end

  def findings(_settings, _facts), do: []

  defp trim(settings) do
    {width, height} = Formats.page_size(settings)

    for {side, value, range} <- [{:width, width, @trim_width}, {:height, height, @trim_height}],
        value < range.first - @slack or value > range.last + @slack do
      %{level: :error, check: :trim, side: side, have: value, min: range.first, max: range.last}
    end
  end

  @doc """
  The fewest and the most pages the format's printer binds on its paper and
  page, as `{least, most}`, or `nil` for a format that names no printer.
  """
  @spec page_range(map()) :: {pos_integer(), pos_integer()} | nil
  def page_range(%{"printer" => "kdp"} = settings) do
    {width, _height} = Formats.page_size(settings)
    page_range(settings["paper"], width)
  end

  def page_range(_settings), do: nil

  defp page_count(settings, %{pages: pages}) do
    {least, most} = page_range(settings)

    cond do
      pages < least -> [%{level: :error, check: :pages_few, have: pages, need: least}]
      pages > most -> [%{level: :error, check: :pages_many, have: pages, need: most}]
      true -> []
    end
  end

  # KDP's table by trim size comes to the page's width: up to 8 in, to
  # 8.25 in, to 8.27 in (A4), and wider.
  defp page_range("color", _width), do: {72, 600}

  defp page_range(paper, width) do
    step =
      cond do
        width <= 8 * @inch + @slack -> 0
        width <= 209_550 + @slack -> 1
        width <= 210_058 + @slack -> 2
        true -> 3
      end

    most = if paper == "cream", do: [776, 750, 730, 550], else: [828, 800, 780, 590]
    {24, Enum.at(most, step)}
  end

  defp margins(%{"margins" => false}, _facts), do: [%{level: :error, check: :no_margins}]

  defp margins(settings, %{pages: pages}) do
    {_most, gutter} = Enum.find(@gutters, List.last(@gutters), fn {most, _} -> pages <= most end)
    other = if bleed?(settings), do: @margin_with_bleed, else: @margin

    facing =
      if settings["facing"] == true, do: [], else: [%{level: :warning, check: :not_facing}]

    edges =
      for {edge, need} <- [inside: gutter, outside: other, top: other, bottom: other],
          have = settings["margin_#{edge}"],
          have < need do
        %{level: :error, check: :margin, edge: edge, have: have, need: need, pages: pages}
      end

    facing ++ edges
  end

  defp bleed?(settings),
    do: Enum.any?(~w(inside outside top bottom), &(settings["bleed_" <> &1] > 0))

  defp bleed(settings, facts) do
    cond do
      bleed?(settings) ->
        inside =
          if settings["bleed_inside"] > 0,
            do: [%{level: :error, check: :bleed_inside, have: settings["bleed_inside"]}],
            else: []

        inside ++
          for edge <- [:outside, :top, :bottom],
              have = settings["bleed_#{edge}"],
              abs(have - @bleed) > @bleed_slack do
            %{level: :error, check: :bleed, edge: edge, have: have, need: @bleed}
          end

      facts.full_page ->
        [%{level: :warning, check: :full_page_without_bleed, need: @bleed}]

      true ->
        []
    end
  end

  defp file(settings, facts) do
    print = if settings["print"] == true, do: [], else: [%{level: :error, check: :not_print}]

    missing =
      if facts.missing > 0,
        do: [%{level: :error, check: :images_missing, count: facts.missing}],
        else: []

    print ++ missing
  end

  # Each image once, at the place it is drawn largest.
  defp images(%{images: images}) do
    images
    |> Enum.filter(&(&1.ppi < @ppi))
    |> Enum.group_by(& &1.file)
    |> Enum.map(fn {_file, placed} -> Enum.min_by(placed, & &1.ppi) end)
    |> Enum.sort_by(& &1.page)
    |> Enum.map(&%{level: :warning, check: :image, page: &1.page, have: &1.ppi, need: @ppi})
  end

  defp cover(nil), do: []
  defp cover(%{artwork: false}), do: [%{level: :warning, check: :cover_unset}]

  defp cover(cover) do
    images =
      for {slot, ppi} <- Enum.sort(cover.resolutions), ppi < @ppi do
        %{level: :warning, check: :cover_image, slot: slot, have: ppi, need: @ppi}
      end

    # One image keeps its middle on the spine: off by more than the folds
    # may move it shows on the spine, and by twice the bleed leaves an edge
    # of the cover bare.
    spine =
      case cover.drawn do
        drawn when is_integer(drawn) and abs(drawn - cover.spine) > @spine_slack ->
          level = if cover.spine - drawn > 2 * cover.bleed, do: :error, else: :warning

          [
            %{
              level: level,
              check: :cover_spine,
              have: max(drawn, 0),
              need: cover.spine,
              pages: cover.pages
            }
          ]

        _ ->
          []
      end

    images ++ spine
  end

  defp texts(%{texts: texts}) do
    for {what, points} <- texts, points < @text do
      %{level: :warning, check: :text, what: what, have: points, need: @text}
    end
  end
end
