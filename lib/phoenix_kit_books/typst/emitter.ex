defmodule PhoenixKitBooks.Typst.Emitter do
  @moduledoc """
  Writes a chapter's Markdown as Typst markup.

  `chapter/2` takes the chapter's blocks (`PhoenixKitBooks.Blocks.parse/1`)
  and answers Typst source in which every block that has an ID is wrapped in
  `#pkb-block("<id>")[…]`. What that function does is the document's choice
  (`PhoenixKitBooks.Typst.Document`): it is how a typeset page knows which
  block stands where, and where a layout setting for one block will apply.

  ## What a manuscript can and cannot do

  A chapter's text is emitted as escaped content, never as Typst code. Every
  character Typst's markup gives a meaning to is escaped (`text/1`), and
  anything that goes into a code position — a link's address, a code block's
  text — goes in as a string literal (`string/1`). A manuscript therefore
  cannot call a Typst function, read a file or import a package.

  Straight quotes, `--`, `---` and `...` are left alone on purpose: Typst
  turns them into typographic quotes, dashes and an ellipsis.

  ## Images

  A figure is `#pkb-figure`. With `images:`, a map from a file's UUID to the
  name the document can read it under, a figure whose file is in the map
  carries that name; any other figure, and a Markdown image, which names an
  address and not a file of the book, is drawn as a placeholder box. Raw HTML
  is left out.
  """

  alias PhoenixKitBooks.{Blocks, Figures}
  alias PhoenixKitBooks.Blocks.Block

  @parse_opts [extension: [table: true, footnotes: true, strikethrough: true, tasklist: true]]

  # A footnote whose text holds a footnote, and so on: stop here.
  @max_footnote_depth 2

  @doc """
  The chapter's blocks as Typst markup.

  A Markdown heading of level *n* becomes a Typst heading of level
  *n* + `:heading_offset` (default 1: level 1 is the chapter's own title).
  `:images` names the image files the document can read (see Images above).
  """
  @spec chapter([Block.t()], keyword()) :: String.t()
  def chapter(blocks, opts \\ []) when is_list(blocks) do
    {nodes, starts} = parse(blocks)

    context = %{
      offset: Keyword.get(opts, :heading_offset, 1),
      images: Keyword.get(opts, :images, %{}),
      footnotes:
        for(%MDEx.FootnoteDefinition{name: name} = note <- nodes, into: %{}, do: {name, note}),
      depth: 0
    }

    by_block = Enum.group_by(nodes, &owner(&1, starts))

    blocks
    |> Enum.with_index()
    |> Enum.map(fn {block, index} ->
      {block, body(block, Map.get(by_block, index, []), context)}
    end)
    |> Enum.reject(fn {_block, body} -> body == "" end)
    |> Enum.map_join(fn
      {%Block{id: nil}, body} -> body <> "\n\n"
      {%Block{id: id}, body} -> "#pkb-block(#{string(id)})[#{body}]\n\n"
    end)
  end

  @doc """
  Text as Typst markup that reads as itself: every character with a meaning
  in markup is escaped.
  """
  @spec text(String.t()) :: String.t()
  def text(text) when is_binary(text) do
    text
    |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "")
    |> String.replace(~r/\s+/, " ")
    |> String.replace(~r/[\\#$*_`<>@\[\]~=+\/]/, "\\\\\\0")
    # `-?` is Typst's soft hyphen.
    |> String.replace("-?", "\\-?")
    # At the start of a line these would open a list.
    |> String.replace(~r/\A( ?)-/, "\\1\\\\-")
    |> String.replace(~r/\A( ?\d+)\./, "\\1\\\\.")
  end

  @doc "Text as a Typst string literal, quotes included."
  @spec string(String.t()) :: String.t()
  def string(text) when is_binary(text) do
    escaped =
      text
      |> String.replace(~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "")
      |> String.replace("\\", "\\\\")
      |> String.replace("\"", "\\\"")
      |> String.replace("\r\n", "\\n")
      |> String.replace("\n", "\\n")
      |> String.replace("\r", "\\n")
      |> String.replace("\t", "\\t")

    "\"" <> escaped <> "\""
  end

  # ── Parsing ────────────────────────────────────────────────────────

  # The chapter is parsed once, whole, so a reference link or a footnote
  # finds its definition in another block. `starts` is each block's first
  # line in that text, in order: a top-level node belongs to the last block
  # that starts at or before it.
  defp parse(blocks) do
    {starts, _line} =
      Enum.map_reduce(blocks, 1, fn block, line ->
        {line, line + length(String.split(block.text, "\n")) + 1}
      end)

    nodes =
      case MDEx.parse_document(Blocks.to_markdown(blocks), @parse_opts) do
        {:ok, %MDEx.Document{nodes: nodes}} -> nodes
        _ -> []
      end

    {nodes, starts}
  end

  defp owner(%{sourcepos: %MDEx.Sourcepos{start: {line, _}}}, starts) when line > 0 do
    starts |> Enum.find_index(&(&1 > line)) |> then(&((&1 || length(starts)) - 1)) |> max(0)
  end

  defp owner(_node, _starts), do: -1

  # ── Blocks ─────────────────────────────────────────────────────────

  defp body(%Block{text: text}, nodes, context) do
    case Figures.parse(text) do
      {:ok, figure} -> figure(figure, context.images)
      :error -> nodes |> Enum.map(&block(&1, context)) |> join_blocks()
    end
  end

  defp blocks(nodes, context), do: nodes |> Enum.map(&block(&1, context)) |> join_blocks()

  defp join_blocks(parts), do: parts |> Enum.reject(&(&1 == "")) |> Enum.join("\n\n")

  defp block(%MDEx.Paragraph{nodes: [%MDEx.Image{} = image]}, _context), do: image(image)
  defp block(%MDEx.Paragraph{nodes: nodes}, context), do: inlines(nodes, context)

  defp block(%MDEx.Heading{level: level, nodes: nodes}, context) do
    "#heading(level: #{min(level + context.offset, 6)})[#{inlines(nodes, context)}];"
  end

  defp block(%MDEx.List{list_type: :ordered, start: start, tight: tight, nodes: items}, context) do
    "#enum(start: #{start}, tight: #{tight}#{items(items, context)});"
  end

  defp block(%MDEx.List{tight: tight, nodes: items}, context) do
    "#list(tight: #{tight}#{items(items, context)});"
  end

  defp block(%MDEx.BlockQuote{nodes: nodes}, context) do
    "#quote(block: true)[#{blocks(nodes, context)}];"
  end

  defp block(%MDEx.CodeBlock{literal: literal, info: info}, _context) do
    language =
      case Regex.run(~r/\A[\w+#.-]{1,40}/, info || "") do
        [name] -> "lang: #{string(name)}, "
        nil -> ""
      end

    "#raw(block: true, #{language}#{string(String.trim_trailing(literal, "\n"))});"
  end

  defp block(%MDEx.Table{nodes: rows, alignments: alignments}, context) do
    columns = rows |> Enum.map(&length(&1.nodes)) |> Enum.max(fn -> 1 end) |> max(1)

    align =
      alignments
      |> Enum.map(fn
        :center -> "center"
        :right -> "right"
        _ -> "left"
      end)
      |> Kernel.++(List.duplicate("left", columns))
      |> Enum.take(columns)
      |> Enum.join(", ")

    cells =
      Enum.map_join(rows, ", ", fn %{nodes: cells} = row ->
        cells =
          cells
          |> Enum.map(&"[#{inlines(&1.nodes, context)}]")
          |> Kernel.++(List.duplicate("[]", columns))
          |> Enum.take(columns)
          |> Enum.join(", ")

        if Map.get(row, :header), do: "table.header(#{cells})", else: cells
      end)

    "#table(columns: #{columns}, align: (#{align},), #{cells});"
  end

  defp block(%MDEx.ThematicBreak{}, _context), do: "#pkb-break();"
  defp block(%MDEx.FootnoteDefinition{}, _context), do: ""
  defp block(%MDEx.HtmlBlock{}, _context), do: ""
  defp block(%{nodes: nodes}, context) when is_list(nodes), do: blocks(nodes, context)
  defp block(%{literal: literal}, _context) when is_binary(literal), do: text(literal)
  defp block(_node, _context), do: ""

  defp items(items, context) do
    Enum.map_join(items, fn
      %MDEx.TaskItem{checked: checked, nodes: nodes} ->
        ", [#{if checked, do: "☑", else: "☐"} #{blocks(nodes, context)}]"

      %{nodes: nodes} ->
        ", [#{blocks(nodes, context)}]"
    end)
  end

  # ── Inline content ─────────────────────────────────────────────────

  defp inlines(nodes, context), do: Enum.map_join(nodes, &inline(&1, context))

  defp inline(%MDEx.Text{literal: literal}, _context), do: text(literal)
  defp inline(%MDEx.SoftBreak{}, _context), do: " "
  defp inline(%MDEx.LineBreak{}, _context), do: "#linebreak();"
  defp inline(%MDEx.Emph{nodes: nodes}, context), do: "#emph[#{inlines(nodes, context)}];"
  defp inline(%MDEx.Strong{nodes: nodes}, context), do: "#strong[#{inlines(nodes, context)}];"

  defp inline(%MDEx.Strikethrough{nodes: nodes}, context),
    do: "#strike[#{inlines(nodes, context)}];"

  defp inline(%MDEx.Code{literal: literal}, _context), do: "#raw(#{string(literal)});"

  defp inline(%MDEx.Link{url: url, nodes: nodes}, context) do
    body = inlines(nodes, context)
    if String.trim(url || "") == "", do: body, else: "#link(#{string(url)})[#{body}];"
  end

  defp inline(%MDEx.Image{} = image, _context), do: image(image)

  defp inline(%MDEx.FootnoteReference{name: name}, context) do
    case context.footnotes do
      %{^name => %{nodes: nodes}} when context.depth < @max_footnote_depth ->
        "#footnote[#{blocks(nodes, %{context | depth: context.depth + 1})}];"

      _ ->
        ""
    end
  end

  defp inline(%MDEx.HtmlInline{}, _context), do: ""
  defp inline(%MDEx.ShortCode{emoji: emoji}, _context), do: text(emoji)
  defp inline(%{nodes: nodes}, context) when is_list(nodes), do: inlines(nodes, context)
  defp inline(%{literal: literal}, _context) when is_binary(literal), do: text(literal)
  defp inline(_node, _context), do: ""

  # ── Figures ────────────────────────────────────────────────────────

  defp figure(%Figures{} = figure, images) do
    file =
      case Map.get(images, figure.file) do
        name when is_binary(name) -> "file: #{string(name)}, "
        _ -> ""
      end

    "#pkb-figure(#{file}place: #{string(figure.place)}, credit: [#{text(figure.credit)}])" <>
      "[#{text(figure.caption)}];"
  end

  defp image(%MDEx.Image{title: title, nodes: nodes}) do
    caption = if title in [nil, ""], do: Enum.map_join(nodes, &plain/1), else: title
    "#pkb-figure(place: \"inline\", credit: [])[#{text(caption)}];"
  end

  defp plain(%{literal: literal}) when is_binary(literal), do: literal
  defp plain(%{nodes: nodes}) when is_list(nodes), do: Enum.map_join(nodes, &plain/1)
  defp plain(_node), do: " "
end
