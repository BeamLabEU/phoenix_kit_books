defmodule PhoenixKitBooks.Typst.DocumentTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.{Blocks, Typesetter}
  alias PhoenixKitBooks.Schemas.{Book, Chapter, Format}
  alias PhoenixKitBooks.Typst.Document

  defp book(fields \\ %{}) do
    struct(
      %Book{
        uuid: Ecto.UUID.generate(),
        title: "The #1 Book",
        subtitle: "A *subtitle*",
        language: "en",
        copyright_year: 2026,
        copyright_holder: "Ann <ann@example.com>",
        rights: "All rights reserved.",
        publisher: "Press",
        contributors: [%{"name" => "Ann Author", "role" => "author"}]
      },
      fields
    )
  end

  defp item(kind, title, fields \\ %{}) do
    struct(
      %Chapter{uuid: Ecto.UUID.generate(), kind: kind, title: title, heading_depth: 1},
      fields
    )
  end

  defp text(markdown), do: [] |> Blocks.attach(markdown) |> Blocks.dump()

  defp pdf(settings \\ %{}), do: %Format{kind: "pdf", settings: settings}

  test "the page comes from the format: size, and inside and outside margins when pages face" do
    {source, _} = Document.source(book(), pdf(), [])

    assert source =~ "width: 148.000mm, height: 210.000mm"

    assert source =~
             "margin: (inside: 20.000mm, outside: 15.000mm, top: 15.000mm, bottom: 20.000mm)"
  end

  test "pages that do not face have a left and a right margin; no margins is none" do
    {source, _} = Document.source(book(), pdf(%{"facing" => false, "size" => "letter"}), [])
    assert source =~ "width: 215.900mm, height: 279.400mm"
    assert source =~ "margin: (left: 20.000mm, right: 15.000mm"

    {source, _} = Document.source(book(), pdf(%{"margins" => false}), [])
    assert source =~ "margin: 0mm"
  end

  test "a format's bleed makes the page larger only when asked for, and the text stays in place" do
    bleed = %{"bleed_outside" => 3_000, "bleed_top" => 3_000, "bleed_bottom" => 5_000}
    chapter = item("chapter", "One", %{content: text("Some text.\n")})

    {trimmed, _} = Document.source(book(), pdf(bleed), [chapter])
    assert trimmed == Document.source(book(), pdf(), [chapter]) |> elem(0)

    {source, _} = Document.source(book(), pdf(bleed), [chapter], bleed: true)
    assert source =~ "width: 151.000mm, height: 218.000mm"

    assert source =~
             "margin: (inside: 20.000mm, outside: 18.000mm, top: 18.000mm, bottom: 25.000mm)"

    assert source =~ "header-ascent: 30% - 0.900mm, footer-descent: 30% - 1.500mm"
    assert {:ok, "%PDF" <> _} = Typesetter.pdf(source)

    # Pages that do not face, and a format without margins, have it too.
    plain = Map.merge(bleed, %{"facing" => false, "margins" => false})
    {source, _} = Document.source(book(), pdf(plain), [chapter], bleed: true)
    assert source =~ "margin: (left: 0.000mm, right: 3.000mm, top: 3.000mm, bottom: 5.000mm)"
    assert {:ok, [_ | _]} = Typesetter.svg(source)
  end

  describe "a format for a printer" do
    @alpha Base.decode64!(
             "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
           )
    @plate "0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57"

    # A chapter with a link and a footnote, the contents, and a full-page
    # gallery with a caption over an image that has an alpha channel.
    defp printed(settings, opts \\ []) do
      text = "See [the site](https://example.com) and a note.[^1]\n\n[^1]: The note, *set*.\n"

      gallery =
        item("gallery", "Plates", %{
          gallery: %{
            "full_page" => true,
            "fit" => "cover",
            "images" => [%{"id" => "i1", "file" => @plate, "caption" => "A plate"}]
          }
        })

      items = [
        item("contents", "Contents"),
        item("chapter", "One", %{content: text(text)}),
        gallery
      ]

      Document.source(book(), pdf(settings), items, opts) |> elem(0)
    end

    # PDF/A-1b wants a date and allows nothing transparent.
    defp checked(source, assets),
      do:
        Typesetter.Nif.pdf(
          "#set document(date: datetime(year: 2026, month: 1, day: 1))\n" <> source,
          assets,
          ["a-1b"]
        )

    test "has no bookmarks and no links, and keeps what they showed" do
      {:ok, screen} = Typesetter.pdf(printed(%{}))
      {:ok, print} = Typesetter.pdf(printed(%{"print" => true}))

      assert screen =~ ~r{/Subtype\s*/Link}
      assert screen =~ "/Outlines"
      refute print =~ ~r{/Subtype\s*/Link}
      refute print =~ "/Outlines"
      refute print =~ "/Annots"

      # The contents, the link's text and the footnote are all still set.
      {:ok, pages} = Typesetter.svg(printed(%{"print" => true}))
      {:ok, plain} = Typesetter.svg(printed(%{}))
      assert length(pages) == length(plain)
    end

    test "keeps the marks a page on screen is read by" do
      source = printed(%{"print" => true}, marks: true)
      {:ok, pages} = Typesetter.svg(source)
      assert Enum.join(pages) =~ Document.mark_prefix()
    end

    test "has nothing transparent in what the document draws" do
      assert {:error, {:typeset, reason}} = checked(printed(%{}), %{})
      assert reason =~ "transparency"
      assert {:ok, "%PDF" <> _} = checked(printed(%{"print" => true}), %{})
    end

    @tag :imagemagick
    test "takes its images flattened" do
      images = %{@plate => "plate.png"}
      source = printed(%{"print" => true}, images: images)
      assert {:error, {:typeset, reason}} = checked(source, %{"plate.png" => @alpha})
      assert reason =~ "transparency"

      refute PhoenixKitBooks.Opaque.opaque?(@alpha)
      flat = PhoenixKitBooks.Opaque.image(%{name: "plate.png", data: @alpha})
      assert %{name: "plate.jpg", data: <<0xFF, 0xD8, _::binary>>} = flat
      assert PhoenixKitBooks.Opaque.opaque?(flat.data)
      assert PhoenixKitBooks.Opaque.image(flat) == flat

      source = printed(%{"print" => true}, images: %{@plate => flat.name})
      assert {:ok, "%PDF" <> _} = checked(source, %{flat.name => flat.data})
    end
  end

  test "a probed image stands in a link that names it" do
    plate = "0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57"

    png =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
      )

    gallery =
      item("gallery", "Plates", %{gallery: %{"images" => [%{"id" => "i1", "file" => plate}]}})

    chapter = item("chapter", "One", %{content: text("Some text.\n")})
    facing = %{book() | settings: %{"styles" => %{"opening_page" => "right"}}}
    images = %{plate => plate <> ".png"}
    assets = %{(plate <> ".png") => png}

    for print <- [false, true] do
      format = pdf(%{"print" => print})

      {plain, _} = Document.source(facing, format, [chapter, gallery], images: images)
      {:ok, pages} = Typesetter.svg(plain, assets)
      refute Enum.join(pages) =~ Document.image_prefix()

      {probed, _} =
        Document.source(facing, format, [chapter, gallery], images: images, probes: true)

      {:ok, [one, _blank, plates]} = Typesetter.svg(probed, assets)
      assert plates =~ Document.image_prefix() <> plate <> ".png"
      refute one =~ Document.image_prefix()
    end
  end

  test "marks are on only when asked for" do
    assert Document.source(book(), pdf(), []) |> elem(0) =~ "#let pkb-marks = false"
    assert Document.source(book(), pdf(), [], marks: true) |> elem(0) =~ "#let pkb-marks = true"
  end

  test "targets name the outline item of every block and of every opening" do
    one = item("chapter", "One", %{content: text("First.\n\nSecond.\n")})
    title = item("title_page", "Title")

    {_source, targets} = Document.source(book(), pdf(), [title, one])

    ids = for %{id: id} <- Blocks.parse(one.content), do: id
    assert length(ids) == 2
    for id <- ids, do: assert(targets[id] == one.uuid)
    assert targets[one.uuid] == one.uuid
    assert targets[title.uuid] == title.uuid
    assert map_size(targets) == 4
  end

  test "only chapters are numbered, in their own count" do
    items = [
      item("preface", "Before", %{content: text("P.\n")}),
      item("chapter", "First", %{content: text("A.\n")}),
      item("chapter", "Second", %{content: text("B.\n")})
    ]

    {source, _} = Document.source(book(), pdf(), items)

    assert source =~ ~r/#pkb-opening\("[^"]+", outlined: true\)\[Before\]/
    assert source =~ ~r/#pkb-opening\("[^"]+", number: \[1\], outlined: true\)\[First\]/
    assert source =~ ~r/#pkb-opening\("[^"]+", number: \[2\], outlined: true\)\[Second\]/
  end

  test "an item left out of the contents is not outlined" do
    hidden = item("chapter", "Hidden", %{content: text("A.\n"), include_in_contents: false})
    {source, _} = Document.source(book(), pdf(), [hidden])
    assert source =~ "outlined: false)[Hidden]"
  end

  test "the contents page lists headings down to its depth" do
    {source, _} =
      Document.source(book(), pdf(), [item("contents", "Contents", %{heading_depth: 2})])

    assert source =~ "#outline(title: none, depth: 3)"
  end

  test "a whole book typesets, with its properties as text" do
    chapter =
      text("""
      # A heading

      Text with a footnote.[^1] And "quotes" -- dashes.

      <Figure file="0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57">Caption</Figure>

      [^1]: The note.
      """)

    items = [
      item("title_page", "Title"),
      item("copyright_page", "Copyright"),
      item("contents", "Contents"),
      item("preface", "Preface", %{content: chapter}),
      item("chapter", "One #hash", %{content: chapter}),
      item("gallery", "Plates", %{gallery: %{"images" => [%{"caption" => "A *plate*"}]}})
    ]

    for marks <- [true, false] do
      {source, _} = Document.source(book(), pdf(), items, marks: marks)
      assert {:ok, pages} = Typesetter.svg(source)
      # Title, copyright, contents, preface, chapter, gallery: a page each at least.
      assert length(pages) >= 6
    end

    {source, _} = Document.source(book(), pdf(), items)
    assert {:ok, "%PDF" <> _} = Typesetter.pdf(source)
  end

  # A 1 × 1 PNG.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
       )

  describe "images" do
    @file_uuid "0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57"

    test "a figure whose file the document can read is that image; any other is a box" do
      known =
        item("chapter", "One", %{content: text(~s|<Figure file="#{@file_uuid}">Seen</Figure>\n|)})

      images = %{@file_uuid => @file_uuid <> ".png"}

      {with_image, _} = Document.source(book(), pdf(), [known], images: images)

      assert with_image =~
               ~s|#pkb-figure(file: "#{@file_uuid}.png", place: "inline", credit: [])[Seen];|

      assert {:ok, [_ | _]} = Typesetter.svg(with_image, %{(@file_uuid <> ".png") => @png})

      {without, _} = Document.source(book(), pdf(), [known])
      assert without =~ ~s|#pkb-figure(place: "inline", credit: [])[Seen];|
      assert {:ok, [_ | _]} = Typesetter.svg(without)
    end

    test "an image the document was not given cannot be read" do
      {source, _} =
        Document.source(
          book(),
          pdf(),
          [
            item("chapter", "One", %{content: text(~s|<Figure file="#{@file_uuid}"/>\n|)})
          ],
          images: %{@file_uuid => "/etc/hostname"}
        )

      assert {:error, {:typeset, _}} = Typesetter.svg(source)
    end

    test "a gallery is set a page of its layout at a time, with captions when it shows them" do
      image = fn n ->
        %{"id" => "i#{n}", "file" => @file_uuid, "caption" => "Plate #{n}", "credit" => "A*B"}
      end

      gallery = fn settings ->
        item("gallery", "Plates", %{
          gallery: Map.merge(%{"images" => Enum.map(1..3, image)}, settings)
        })
      end

      images = %{@file_uuid => "plate.png"}

      {source, targets} =
        Document.source(book(), pdf(), [gallery.(%{"layout" => "side", "fit" => "cover"})],
          images: images
        )

      assert source =~
               ~s|pkb-gallery(layout: "side", fit: "cover", width: 100%, height: 70%, at: center + top, note: (place: "below", align: auto, size: 0.88em, style: "italic", line: false), (file: "plate.png", at: center + horizon, caption: [Plate 1], credit: [A\\*B]), (file: "plate.png", at: center + horizon, caption: [Plate 2]|

      # Three images, two to a page: two pages of the gallery.
      assert length(String.split(source, ", pkb-gallery(layout:")) == 3
      assert map_size(targets) == 1
      assert {:ok, pages} = Typesetter.svg(source, %{"plate.png" => @png})
      assert length(pages) >= 2

      # Captions and credits are each shown or left out.
      {credited, _} =
        Document.source(book(), pdf(), [gallery.(%{"captions" => false})], images: images)

      assert credited =~
               ~s|(file: "plate.png", at: center + horizon, caption: [], credit: [A\\*B])|

      {uncredited, _} =
        Document.source(book(), pdf(), [gallery.(%{"credits" => false})], images: images)

      assert uncredited =~
               ~s|(file: "plate.png", at: center + horizon, caption: [Plate 1], credit: [])|

      {silent, _} =
        Document.source(
          book(),
          pdf(),
          [gallery.(%{"captions" => false, "credits" => false})],
          images: images
        )

      assert silent =~ ~s|(file: "plate.png", at: center + horizon, caption: [], credit: [])|

      # The title is on the page unless the gallery hides it; hidden, it is
      # still a heading the contents and the running header find.
      {titled, _} = Document.source(book(), pdf(), [gallery.(%{})], images: images)
      refute titled =~ "#pkb-opening-unseen("

      {untitled, _} =
        Document.source(book(), pdf(), [gallery.(%{"title" => false})], images: images)

      assert untitled =~ ~r/#pkb-opening-unseen\(outlined: (true|false)\)\[Plates\]/
      refute untitled =~ "#pkb-opening("
      assert {:ok, pages} = Typesetter.svg(untitled, %{"plate.png" => @png})
      assert length(pages) == 3

      for layout <- ~w(single stacked side grid) do
        {source, _} = Document.source(book(), pdf(), [gallery.(%{"layout" => layout})])
        assert source =~ "(file: none, at: center + horizon, caption: [Plate 1]"
        assert {:ok, _} = Typesetter.svg(source)
      end
    end

    test "a gallery's captions are set as the gallery says" do
      alias PhoenixKitBooks.Galleries

      gallery = fn settings ->
        image = %{"id" => "i", "file" => @file_uuid, "caption" => "A #plate", "credit" => "By me"}
        item("gallery", "Plates", %{gallery: Map.merge(%{"images" => [image]}, settings)})
      end

      images = %{@file_uuid => "plate.png"}

      {source, _} =
        Document.source(
          book(),
          pdf(),
          [
            gallery.(%{
              "caption_place" => "over",
              "caption_align" => "right",
              "caption_size" => "large",
              "caption_style" => "regular",
              "credit_line" => true
            })
          ],
          images: images
        )

      assert source =~
               ~s|note: (place: "over", align: right, size: 1em, style: "normal", line: true), (file: "plate.png"|

      # A name the page does not know is set as the default, never written out.
      {source, _} =
        Document.source(
          book(),
          pdf(),
          [gallery.(%{"caption_place" => "x\") #panic(", "caption_align" => "top"})],
          images: images
        )

      assert source =~ ~s|note: (place: "below", align: auto, |

      # Every choice typesets on one page, fitted and filled, with a file and without.
      for {option, names} <- Galleries.choices(),
          String.starts_with?(option, "caption_"),
          name <- names,
          fit <- ~w(contain cover),
          line <- [true, false],
          known <- [images, %{}] do
        item = gallery.(%{option => name, "fit" => fit, "credit_line" => line, "title" => false})
        {source, _} = Document.source(book(), pdf(), [item], images: known)
        assert {:ok, pages} = Typesetter.svg(source, %{"plate.png" => @png})
        assert length(pages) == 1, "#{option}: #{name} (#{fit}) took #{length(pages)} pages"
      end
    end

    test "a full-page gallery fills its pages to the edges" do
      image = fn n -> %{"id" => "i#{n}", "file" => @file_uuid, "caption" => "Plate #{n}"} end

      gallery = fn settings ->
        item("gallery", "Plates", %{
          gallery: Map.merge(%{"images" => Enum.map(1..3, image), "full_page" => true}, settings)
        })
      end

      images = %{@file_uuid => "plate.png"}
      assets = %{"plate.png" => @png}

      # Its own frame, title and caption position give way to the page.
      own = %{"width" => "small", "vertical" => "bottom", "caption_place" => "above"}
      {source, targets} = Document.source(book(), pdf(), [gallery.(own)], images: images)

      assert source =~ "#pkb-turn()\n#pkb-full-page({ pkb-unseen(outlined: "
      assert source =~ ~s|)[Plates]; pkb-block("|

      assert source =~
               ~s|pkb-full-gallery(layout: "single", fit: "contain", note: (place: "over", |

      assert length(String.split(source, "#pkb-full-page(")) == 4
      refute source =~ "#pkb-opening("
      assert map_size(targets) == 1

      # A page each and no more: with marks, with pages that face and open on
      # the right, between two chapters, in every layout.
      chapter = fn title -> item("chapter", title, %{content: text("Some text.\n")}) end
      facing = %{book() | settings: %{"styles" => %{"opening_page" => "right"}}}

      for marks <- [true, false], layout <- ~w(single stacked side grid) do
        plates = %{"single" => 3, "stacked" => 2, "side" => 2, "grid" => 1}[layout]
        items = [chapter.("One"), gallery.(%{"layout" => layout}), chapter.("Two")]

        {source, _} = Document.source(book(), pdf(), items, images: images, marks: marks)
        assert {:ok, pages} = Typesetter.svg(source, assets)
        assert length(pages) == plates + 2, "#{layout}: #{length(pages)} pages"

        {source, _} =
          Document.source(facing, pdf(%{"facing" => true}), items, images: images, marks: marks)

        assert {:ok, pages} = Typesetter.svg(source, assets)
        # One, a blank left page, the plates, then Two on the next right page.
        assert length(pages) in (plates + 3)..(plates + 4), "#{layout}: #{length(pages)} pages"

        # The format's bleed makes the page larger and adds none.
        for fit <- ~w(contain cover) do
          items = [
            chapter.("One"),
            gallery.(%{"layout" => layout, "fit" => fit}),
            chapter.("Two")
          ]

          bleed = %{"bleed_outside" => 3_000, "bleed_top" => 3_000, "bleed_bottom" => 5_000}

          {source, _} =
            Document.source(book(), pdf(bleed), items, images: images, marks: marks, bleed: true)

          assert {:ok, pages} = Typesetter.svg(source, assets)
          assert length(pages) == plates + 2, "#{layout} with bleed: #{length(pages)} pages"
        end
      end

      # Without an image there is no page to fill: it opens as any gallery.
      {empty, _} = Document.source(book(), pdf(), [gallery.(%{"images" => []})])
      refute empty =~ "#pkb-full-page("
      assert empty =~ "#pkb-opening-unseen("
      assert {:ok, _} = Typesetter.svg(empty)
    end

    test "a gallery's frame takes its share of the page and stands where the gallery says" do
      alias PhoenixKitBooks.Galleries

      image = fn position ->
        %{"id" => position, "file" => @file_uuid, "caption" => "Held", "position" => position}
      end

      gallery = fn settings ->
        item("gallery", "Plates", %{
          gallery: Map.merge(%{"images" => Enum.map(~w(left top), image)}, settings)
        })
      end

      images = %{@file_uuid => "plate.png"}
      assets = %{"plate.png" => @png}

      {source, _} =
        Document.source(
          book(),
          pdf(),
          [
            gallery.(%{
              "width" => "small",
              "height" => "large",
              "vertical" => "center",
              "horizontal" => "right"
            })
          ],
          images: images
        )

      assert source =~ "width: 50%, height: 85%, at: right + horizon, note: ("
      assert source =~ ~s|(file: "plate.png", at: left + horizon, caption: [Held]|
      assert source =~ ~s|(file: "plate.png", at: center + top, caption: [Held]|

      # Every choice typesets, fitted and filled, with and without marks, and
      # no frame pushes its images onto a page of their own.
      for {option, choices} <- [
            {"width", Galleries.sizes()},
            {"height", Galleries.sizes()},
            {"vertical", Galleries.verticals()},
            {"horizontal", Galleries.horizontals()}
          ],
          choice <- choices,
          fit <- ~w(contain cover),
          marks <- [true, false] do
        item = gallery.(%{option => choice, "fit" => fit, "title" => choice != "full"})
        {source, _} = Document.source(book(), pdf(), [item], images: images, marks: marks)
        assert {:ok, pages} = Typesetter.svg(source, assets)
        assert length(pages) == 2, "#{option}: #{choice} (#{fit}) took #{length(pages)} pages"
      end
    end
  end

  describe "page templates" do
    alias PhoenixKitBooks.Layout

    test "the built-in ones: title and item title in the header, the number below" do
      {source, _} = Document.source(book(), pdf(), [])

      assert source =~
               "body: (footer: (recto: ((chapter) => [], (chapter) => counter(page).display(), (chapter) => [],), " <>
                 "verso: ((chapter) => [], (chapter) => counter(page).display(), (chapter) => [],)), " <>
                 "header: (recto: ((chapter) => [], (chapter) => [], (chapter) => emph(chapter),), " <>
                 "verso: ((chapter) => smallcaps(pkb-title), (chapter) => [], (chapter) => [],)))"

      assert source =~ ~s|header: pkb-furniture("header"), footer: pkb-furniture("footer")|
    end

    test "the book's own are written as code, and its text as text" do
      {:ok, layout} =
        Layout.cast(Layout.defaults(), "opening", %{
          "header" => %{
            "recto" => %{
              "left" => %{"kind" => "text", "text" => "#panic(1) *draft*"},
              "center" => %{"kind" => "author"}
            }
          }
        })

      items = [item("chapter", "One", %{content: text("Text.\n")})]
      {source, _} = Document.source(book(%{settings: %{"layout" => layout}}), pdf(), items)

      assert source =~
               "(chapter) => [\\#panic(1) \\*draft\\*], (chapter) => pkb-author, (chapter) => [],"

      assert source =~ "#let pkb-author = [Ann Author]"
      assert {:ok, [_]} = Typesetter.svg(source)
    end

    test "every kind typesets on facing and on single pages" do
      slots = fn kinds ->
        for {slot, kind} <- Enum.zip(Layout.slots(), kinds), into: %{} do
          {slot, %{"kind" => kind, "text" => "Own text"}}
        end
      end

      params = %{
        "header" => %{
          "verso" => slots.(~w(page title chapter)),
          "recto" => slots.(~w(author text none))
        },
        "footer" => %{
          "verso" => slots.(~w(text text text)),
          "recto" => slots.(~w(chapter page title))
        }
      }

      layout =
        Enum.reduce(Layout.masters(), Layout.defaults(), fn master, layout ->
          {:ok, layout} = Layout.cast(layout, master, params)
          layout
        end)

      long = String.duplicate("Type was cast in lead and set by hand. ", 300)
      items = [item("title_page", "T"), item("chapter", "One", %{content: text(long <> "\n")})]

      for facing <- [true, false] do
        {source, _} =
          Document.source(
            book(%{settings: %{"layout" => layout}}),
            pdf(%{"facing" => facing}),
            items
          )

        assert {:ok, pages} = Typesetter.svg(source)
        assert length(pages) >= 3
      end
    end
  end

  describe "text styles" do
    alias PhoenixKitBooks.Styles

    defp styled(styles, format \\ %{}) do
      {:ok, styles} = Styles.cast(Styles.defaults(), styles)
      long = String.duplicate("Type was cast in lead and set by hand. ", 200)

      items = [
        item("chapter", "One", %{content: text("# Heading\n\n" <> long <> "\n\nSecond.\n")}),
        item("chapter", "Two", %{content: text("Text.\n")})
      ]

      Document.source(book(%{settings: %{"styles" => styles}}), pdf(format), items) |> elem(0)
    end

    test "the built-in styles" do
      source = styled(%{})

      assert source =~
               ~s|#set text(font: "Libertinus Serif", size: 10.5pt, lang: "en", hyphenate: true)|

      assert source =~
               "#set par(justify: true, leading: 0.68em, spacing: 0.68em, first-line-indent: 1.2em)"

      assert source =~ "#let pkb-turn() = pagebreak(weak: true)\n"
      assert source =~ "pkb-turn()\n  v(16%)"
      assert source =~ "align(left, {"
      assert source =~ "if number != none and true {"
      refute source =~ "#show heading: set text(font:"
    end

    test "each name comes to something on the page" do
      source =
        styled(%{
          "font" => "New Computer Modern",
          "size" => "12",
          "leading" => "loose",
          "align" => "left",
          "paragraphs" => "space",
          "hyphenate" => "false",
          "heading_font" => "Libertinus Serif",
          "opening_title" => "large",
          "opening_align" => "center",
          "opening_number" => "false",
          "opening_sink" => "none",
          "opening_page" => "right"
        })

      assert source =~
               ~s|#set text(font: "New Computer Modern", size: 12pt, lang: "en", hyphenate: false)|

      assert source =~
               "#set par(justify: false, leading: 0.8em, spacing: 1.1em, first-line-indent: 0pt)"

      assert source =~ ~s|#show heading: set text(font: "Libertinus Serif")|
      assert source =~ "text(size: 2.4em, weight: \"regular\", it.body)"
      assert source =~ ~s|pagebreak(weak: true, to: "odd")|
      assert source =~ "pkb-turn()\n  v(0pt)"
      assert source =~ "align(center, {"
      assert source =~ "if number != none and false {"
      assert {:ok, _} = Typesetter.svg(source)
    end

    test "a chapter opens on a right-hand page only where pages face" do
      refute styled(%{"opening_page" => "right"}, %{"facing" => false}) =~ ~s|to: "odd"|

      # Two one-page chapters: the second opens on page 2, or on page 3
      # with a blank left-hand page before it.
      short = fn opening_page ->
        {:ok, styles} = Styles.cast(Styles.defaults(), %{"opening_page" => opening_page})

        items = [
          item("chapter", "One", %{content: text("Text.\n")}),
          item("chapter", "Two", %{content: text("Text.\n")})
        ]

        {source, _} = Document.source(book(%{settings: %{"styles" => styles}}), pdf(), items)
        {:ok, pages} = Typesetter.svg(source)
        pages
      end

      assert length(short.("any")) == 2
      assert [one, blank, two] = short.("right")

      # The blank page carries no header and no page number; its neighbours do.
      assert one =~ "<use"
      assert two =~ "<use"
      refute blank =~ "<use"
    end

    test "every choice of every option typesets" do
      for option <- Styles.options(),
          not Styles.switch?(option),
          choice <- Styles.choices(option) do
        assert {:ok, [_ | _]} = Typesetter.svg(styled(%{option => choice})),
               "#{option}: #{choice}"
      end
    end

    test "a larger size makes a longer book" do
      {:ok, small} = Typesetter.svg(styled(%{"size" => "9"}))
      {:ok, large} = Typesetter.svg(styled(%{"size" => "12", "leading" => "loose"}))
      assert length(large) > length(small)
    end
  end

  test "a book with no properties and an empty outline still typesets" do
    {source, targets} = Document.source(%Book{uuid: Ecto.UUID.generate(), title: nil}, pdf(), [])
    assert targets == %{}
    assert {:ok, _} = Typesetter.svg(source)

    empty = [item("title_page", nil), item("copyright_page", nil), item("chapter", nil)]
    {source, _} = Document.source(%Book{uuid: Ecto.UUID.generate()}, pdf(), empty)
    assert {:ok, _} = Typesetter.svg(source)
  end

  test "a language Typst does not know by that name falls back to its base, or to English" do
    assert Document.source(book(%{language: "et-EE"}), pdf(), []) |> elem(0) =~ ~s|lang: "et"|
    assert Document.source(book(%{language: nil}), pdf(), []) |> elem(0) =~ ~s|lang: "en"|
  end
end
