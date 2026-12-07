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
               ~s|pkb-gallery(layout: "side", fit: "cover", (file: "plate.png", caption: [Plate 1], credit: [A\\*B]), (file: "plate.png", caption: [Plate 2]|

      # Three images, two to a page: two pages of the gallery.
      assert length(String.split(source, ", pkb-gallery(layout:")) == 3
      assert map_size(targets) == 1
      assert {:ok, pages} = Typesetter.svg(source, %{"plate.png" => @png})
      assert length(pages) >= 2

      {silent, _} =
        Document.source(book(), pdf(), [gallery.(%{"captions" => false})], images: images)

      assert silent =~ ~s|(file: "plate.png", caption: [], credit: [])|

      for layout <- ~w(single stacked side grid) do
        {source, _} = Document.source(book(), pdf(), [gallery.(%{"layout" => layout})])
        assert source =~ "(file: none, caption: [Plate 1]"
        assert {:ok, _} = Typesetter.svg(source)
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
