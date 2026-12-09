defmodule PhoenixKitBooks.Typst.Cover do
  @moduledoc """
  A book's cover as one Typst page: the back, the spine and the front side
  by side, as `PhoenixKitBooks.Covers.geometry/2` measured them.

  Nothing of the book becomes Typst code here either: the title and the
  author go through `Emitter.text/1`, a file's name and the colour through
  `Emitter.string/1`, and every length is written from whole micrometres.

  With two images each fills its panel, cut to it around its middle, and
  the spine between them is the cover's colour with the title and the
  author down it when the book is thick enough to have text there. With one
  image it is as high as the page and its middle is the spine's. A place
  with no image is a grey panel.
  """

  alias PhoenixKitBooks.{Covers, Styles}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Typst.Emitter

  @doc """
  The cover as Typst source.

  Options:

    * `:images` - a map from an image file's UUID to the name the typesetter
      can read it under
    * `:guides` - draw the trim, the folds, the safe area and the barcode's
      place over the cover (default `false`)
    * `:labels` - the guides' words, `%{barcode: "…"}`
    * `:art` - draw the artwork (default `true`); without it the page is
      white under its guides
  """
  @spec source(Book.t(), Covers.geometry(), Covers.t(), keyword()) :: String.t()
  def source(%Book{} = book, geometry, cover, opts \\ []) do
    images = Keyword.get(opts, :images, %{})
    file = fn slot -> name(Map.get(images, cover[slot])) end
    {trim_width, trim_height} = geometry.trim
    panel = trim_width + geometry.bleed

    art =
      cond do
        Keyword.get(opts, :art, true) == false ->
          ""

        cover["mode"] == "one" ->
          "#pkb-wrap(#{file.("wrap")})"

        true ->
          """
          #place(top + left, pkb-panel(#{file.("back")}, #{mm(panel)}, fill: #{color(cover)}))
          #place(top + left, dx: #{mm(panel)}, rect(width: #{mm(geometry.spine)}, height: 100%, fill: #{color(cover)}))
          #{spine_text(book, geometry, cover)}
          #place(top + left, dx: #{mm(panel + geometry.spine)}, pkb-panel(#{file.("front")}, #{mm(panel)}))
          """
      end

    """
    #set page(width: #{mm(geometry.width)}, height: #{mm(geometry.height)}, margin: 0pt)
    #set text(font: #{Emitter.string(Styles.read(book)["font"])})
    #set par(justify: false, first-line-indent: 0pt)

    #let pkb-empty(width) = rect(width: width, height: 100%, fill: luma(225))

    // An image fills its panel and is cut to it around its middle.
    #let pkb-panel(file, width, fill: none) = if file == none {
      if fill == none { pkb-empty(width) } else { rect(width: width, height: 100%, fill: fill) }
    } else {
      context {
        let natural = measure(image(file))
        let scale = calc.max(width / natural.width, #{mm(geometry.height)} / natural.height)
        box(width: width, height: #{mm(geometry.height)}, clip: true,
          place(center + horizon, image(file, width: natural.width * scale, height: natural.height * scale)))
      }
    }

    // One image is as high as the page; its middle is the spine's.
    #let pkb-wrap(file) = if file == none { pkb-empty(100%) } else {
      box(width: 100%, height: 100%, clip: true, place(center + horizon, image(file, height: #{mm(geometry.height)})))
    }

    #{art}
    #{if Keyword.get(opts, :guides, false), do: guides(geometry, trim_width, trim_height, opts), else: ""}
    """
  end

  defp name(name) when is_binary(name), do: Emitter.string(name)
  defp name(_none), do: "none"

  defp color(%{"color" => color}), do: "rgb(#{Emitter.string(color)})"

  # The title and the author run down the spine, read with the book lying
  # face up. The text is as large as the spine leaves it between its folds.
  defp spine_text(book, %{spine_text: true} = geometry, %{"spine_text" => true} = cover) do
    {_trim_width, trim_height} = geometry.trim
    room = geometry.spine - 2 * geometry.spine_margin
    size = min(room * 0.8, 5_000)
    ink = if cover["ink"] == "light", do: "white", else: "luma(20)"
    title = Emitter.text(Book.title_in(book, nil))

    author =
      book
      |> Book.contributors_in(nil)
      |> Enum.filter(&(&1.role == "author"))
      |> Enum.map_join(", ", & &1.name)
      |> Emitter.text()

    """
    #place(top + left, dx: #{mm(trim_width(geometry) + geometry.bleed)},
      box(width: #{mm(geometry.spine)}, height: 100%, align(center + horizon,
        rotate(90deg, reflow: true, box(width: #{mm(trim_height - 8 * geometry.safe)}, height: #{mm(room)},
          align(horizon, text(size: #{mm(round(size))}, fill: #{ink}, top-edge: "cap-height", bottom-edge: "baseline",
            grid(columns: (1fr, auto), column-gutter: 1em, [#{title}], [#{author}]))))))))
    """
  end

  defp spine_text(_book, _geometry, _cover), do: ""

  defp trim_width(%{trim: {width, _height}}), do: width

  defp guides(geometry, trim_width, trim_height, opts) do
    bleed = geometry.bleed
    safe = geometry.safe
    fold = bleed + trim_width
    barcode = geometry.barcode
    label = Emitter.text(to_string(Keyword.get(opts, :labels, %{})[:barcode] || ""))

    safe_box = fn left ->
      "#place(top + left, dx: #{mm(left + safe)}, dy: #{mm(bleed + safe)}, " <>
        "rect(width: #{mm(trim_width - 2 * safe)}, height: #{mm(trim_height - 2 * safe)}, " <>
        "stroke: (paint: rgb(\"#0a84ff\"), thickness: 0.5pt, dash: \"dashed\")))"
    end

    """
    #place(top + left, dx: #{mm(bleed)}, dy: #{mm(bleed)}, rect(width: #{mm(2 * trim_width + geometry.spine)}, height: #{mm(trim_height)}, stroke: 0.6pt + rgb("#e6007e")))
    #place(top + left, dx: #{mm(fold)}, line(angle: 90deg, length: 100%, stroke: 0.6pt + rgb("#e6007e")))
    #place(top + left, dx: #{mm(fold + geometry.spine)}, line(angle: 90deg, length: 100%, stroke: 0.6pt + rgb("#e6007e")))
    #{safe_box.(bleed)}
    #{safe_box.(fold + geometry.spine)}
    #place(top + left, dx: #{mm(barcode.x)}, dy: #{mm(barcode.y)}, rect(width: #{mm(barcode.width)}, height: #{mm(barcode.height)}, fill: white, stroke: (paint: luma(60), thickness: 0.5pt, dash: "dashed"), align(center + horizon, text(size: 8pt, fill: luma(60))[#{label}])))
    """
  end

  # Whole micrometres as millimetres, without a float's rounding.
  defp mm(micrometres) when is_integer(micrometres) and micrometres >= 0 do
    "#{div(micrometres, 1000)}.#{micrometres |> rem(1000) |> Integer.to_string() |> String.pad_leading(3, "0")}mm"
  end

  defp mm(micrometres) when is_integer(micrometres), do: "-" <> mm(-micrometres)
  defp mm(micrometres) when is_float(micrometres), do: mm(round(micrometres))
end
