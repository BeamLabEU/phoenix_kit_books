defmodule PhoenixKitBooks.Blocks do
  @moduledoc """
  Splits a chapter's Markdown into blocks and keeps each block's ID stable
  across edits.

  A chapter file stores every block under a marker line:

      <!--b:0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57-->
      Gutenberg's first press stood in Mainz.

  The editor never sees the markers. The life of a chapter is:

    1. `parse/1` the stored file into blocks (IDs read from the markers);
    2. `to_markdown/1` gives the editor clean Markdown;
    3. on save, `attach/3` splits the edited Markdown and carries the old IDs
       over to the blocks they still belong to;
    4. `dump/1` writes the blocks back with their markers.

  Block text is sliced from the source by line, never re-rendered, so a block
  the author did not touch is byte-identical after a save.

  ## How IDs are carried over

  `attach/3` works in four passes, each only on what the previous one left:

    1. blocks whose text is unchanged and in the same order keep their ID;
    2. blocks whose text is unchanged but moved keep their ID;
    3. inside each changed region, removed and inserted blocks are paired by
       `similarity/2` when it reaches the threshold (an edit, a split, a merge);
    4. the same pairing across regions (a block both moved and edited).

  Whatever is left gets a new UUIDv7. When a block is split or two are merged,
  the first part keeps the ID.
  """

  alias PhoenixKitBooks.Blocks.Block
  alias PhoenixKitBooks.Figures

  @marker ~r/\A<!--b:([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})-->\s*\z/

  # The corpus passes from 0.35 to 0.5: unrelated prose scores up to about 0.2,
  # a rewrite that keeps half its words about 0.54.
  @threshold 0.4

  # A shorter block that is a word-for-word start of a longer one is the head
  # of a split (or of a merge); it needs this many words to count.
  @min_prefix_words 3

  # Below this many words a pair is compared by grapheme rather than by word,
  # so short headings and scripts written without spaces still match.
  @min_words 4

  @parse_opts [extension: [table: true, footnotes: true, strikethrough: true, tasklist: true]]

  @doc "The default similarity threshold of `attach/3`."
  @spec default_threshold() :: float()
  def default_threshold, do: @threshold

  @doc """
  Splits Markdown into its top-level blocks.

  Marker lines are consumed: each gives its ID to the block right below it. A
  marker with no block below it, and a second use of an ID already seen, are
  dropped, so IDs in the result are unique.
  """
  @spec parse(String.t()) :: [Block.t()]
  def parse(markdown) when is_binary(markdown) do
    source = String.replace(markdown, "\r\n", "\n")

    source
    |> segments()
    |> assign_markers()
  end

  @doc "The blocks as clean Markdown, without markers: what the editor is given."
  @spec to_markdown([Block.t()]) :: String.t()
  def to_markdown([]), do: ""
  def to_markdown(blocks), do: Enum.map_join(blocks, "\n\n", & &1.text) <> "\n"

  @doc "Grapheme count of editor Markdown, including block separators and excluding its final newline."
  @spec character_count([Block.t()]) :: non_neg_integer()
  def character_count(blocks) do
    blocks |> Enum.map_join("\n\n", & &1.text) |> String.length()
  end

  @doc "The blocks as stored Markdown, each under its marker line."
  @spec dump([Block.t()]) :: String.t()
  def dump([]), do: ""

  def dump(blocks) do
    Enum.map_join(blocks, "\n\n", fn
      %Block{id: nil, text: text} -> text
      %Block{id: id, text: text} -> marker(id) <> "\n" <> text
    end) <> "\n"
  end

  @doc "The marker line for a block ID."
  @spec marker(String.t()) :: String.t()
  def marker(id), do: "<!--b:" <> id <> "-->"

  @doc """
  Splits `markdown` into blocks and gives each the ID of the block in `old` it
  continues, or a new one.

  Markers present in `markdown` are ignored; only `old` supplies IDs.

  ## Options

    * `:threshold` - the least `similarity/2` at which an edited block keeps
      its ID. Defaults to `default_threshold/0`.
    * `:generator` - a zero-arity function returning a new ID. Defaults to
      `UUIDv7.generate/0`.
  """
  @spec attach([Block.t()], String.t(), keyword()) :: [Block.t()]
  def attach(old, markdown, opts \\ []) when is_list(old) and is_binary(markdown) do
    threshold = Keyword.get(opts, :threshold, @threshold)
    generator = Keyword.get(opts, :generator, &UUIDv7.generate/0)

    old =
      old |> Enum.reject(&is_nil(&1.id)) |> Enum.with_index() |> Map.new(fn {b, i} -> {i, b} end)

    new = markdown |> parse() |> Enum.with_index() |> Map.new(fn {b, i} -> {i, b} end)

    {same, hunks} = align(texts(old), texts(new))

    matches =
      same
      |> match_moved(hunks, old, new)
      |> match_within_hunks(hunks, old, new, threshold)
      |> match_across_hunks(hunks, old, new, threshold)

    for index <- 0..(map_size(new) - 1)//1 do
      block = Map.fetch!(new, index)

      case matches do
        %{^index => old_index} -> %{block | id: Map.fetch!(old, old_index).id}
        _ -> %{block | id: generator.()}
      end
    end
  end

  @doc """
  How alike two blocks' texts are, from `0.0` to `1.0`.

  Identical texts score `1.0`. A text that is the word-for-word start of the
  other scores `0.99`, so the head of a split outranks its tail. Otherwise the
  score is the share of words the two have in common, in order (twice the
  longest common subsequence over the summed lengths).
  """
  @spec similarity(String.t(), String.t()) :: float()
  def similarity(a, a) when is_binary(a), do: 1.0

  def similarity(a, b) when is_binary(a) and is_binary(b) do
    words_a = String.split(a)
    words_b = String.split(b)

    cond do
      words_a == words_b ->
        1.0

      prefix?(words_a, words_b) ->
        0.99

      min(length(words_a), length(words_b)) < @min_words ->
        dice(String.graphemes(a), String.graphemes(b))

      true ->
        dice(words_a, words_b)
    end
  end

  # ── Splitting ──────────────────────────────────────────────────────

  # A `<Figure>` that starts a line is a CommonMark HTML block. Without a
  # blank line after it, the parser would take the next paragraph, list or
  # heading into that block. Those tags are carved out first; every other
  # segment is still sliced from its own text.
  defp segments(source) do
    source
    |> Figures.split_top_level()
    |> Enum.flat_map(fn
      {:figure, tag} -> [{:html, String.trim_trailing(tag)}]
      {:text, text} -> parsed_segments(text)
    end)
  end

  # `{type, text}` for every top-level node, markers included, in source order.
  # A segment runs from its node's first line to the line before the next
  # node's, which keeps anything the parser gives no node of its own (link
  # reference definitions) with the block above it.
  defp parsed_segments(source) do
    lines = String.split(source, "\n")

    starts =
      case top_level_nodes(source) do
        [] -> [{1, :other}]
        [{first, _} | _] = nodes when first > 1 -> [{1, :other} | nodes]
        nodes -> nodes
      end

    ends = starts |> Enum.drop(1) |> Enum.map(fn {line, _} -> line - 1 end)

    starts
    |> Enum.zip(ends ++ [length(lines)])
    |> Enum.map(fn {{first, type}, last} ->
      text =
        lines
        |> Enum.slice((first - 1)..(last - 1)//1)
        |> Enum.join("\n")
        |> String.trim_trailing()

      {type, trim_leading_blank_lines(text)}
    end)
    |> Enum.flat_map(&split_marker_prefix/1)
    |> Enum.reject(fn {_type, text} -> text == "" end)
  end

  # MDEx omits link definitions from its nodes. After a stored marker they
  # therefore share its source slice, but belong to the block the marker names.
  defp split_marker_prefix({:html, text} = segment) do
    case String.split(text, "\n", parts: 2) do
      [first, rest] ->
        if marker_id(:html, first) do
          [{:html, first}, {:other, trim_leading_blank_lines(rest)}]
        else
          [segment]
        end

      _ ->
        [segment]
    end
  end

  defp split_marker_prefix(segment), do: [segment]

  defp trim_leading_blank_lines(text), do: String.replace(text, ~r/\A(?:[ \t]*\n)+/, "")

  defp top_level_nodes(source) do
    case MDEx.parse_document(source, @parse_opts) do
      {:ok, %MDEx.Document{nodes: nodes}} ->
        nodes
        |> Enum.flat_map(fn
          %{sourcepos: %MDEx.Sourcepos{start: {line, _}}} = node when line > 0 ->
            [{line, type(node)}]

          _ ->
            []
        end)
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.dedup_by(&elem(&1, 0))

      _ ->
        []
    end
  end

  defp type(%MDEx.Paragraph{nodes: [%MDEx.Image{}]}), do: :figure
  defp type(%MDEx.Paragraph{}), do: :paragraph
  defp type(%MDEx.Heading{}), do: :heading
  defp type(%MDEx.List{}), do: :list
  defp type(%MDEx.BlockQuote{}), do: :quote
  defp type(%MDEx.CodeBlock{}), do: :code
  defp type(%MDEx.Table{}), do: :table
  defp type(%MDEx.HtmlBlock{}), do: :html
  defp type(%MDEx.ThematicBreak{}), do: :break
  defp type(%MDEx.FootnoteDefinition{}), do: :footnote
  defp type(_), do: :other

  defp assign_markers(segments) do
    {blocks, _pending, _seen} = Enum.reduce(segments, {[], nil, MapSet.new()}, &assign_marker/2)
    Enum.reverse(blocks)
  end

  # `pending` is the ID of a marker still waiting for its block.
  defp assign_marker({type, text}, {blocks, pending, seen}) do
    case marker_id(type, text) do
      nil ->
        id = if pending && not MapSet.member?(seen, pending), do: pending
        seen = if id, do: MapSet.put(seen, id), else: seen
        {[%Block{id: id, type: type, text: text} | blocks], nil, seen}

      id ->
        {blocks, id, seen}
    end
  end

  defp marker_id(:html, text) do
    case Regex.run(@marker, text) do
      [_, id] -> id
      nil -> nil
    end
  end

  defp marker_id(_type, _text), do: nil

  # ── Matching ───────────────────────────────────────────────────────

  defp texts(indexed),
    do: for(i <- 0..(map_size(indexed) - 1)//1, do: Map.fetch!(indexed, i).text)

  # Pass 1. Walks the Myers script of the two text lists. Returns the blocks
  # that stayed (`%{new_index => old_index}`) and the changed regions between
  # them (`[{removed_old_indexes, inserted_new_indexes}]`).
  defp align(old_texts, new_texts) do
    {same, hunks, hunk, _, _} =
      old_texts
      |> List.myers_difference(new_texts)
      |> Enum.reduce({%{}, [], {[], []}, 0, 0}, fn
        {:eq, items}, {same, hunks, hunk, o, n} ->
          count = length(items)
          same = Enum.reduce(0..(count - 1)//1, same, &Map.put(&2, n + &1, o + &1))
          {same, close(hunks, hunk), {[], []}, o + count, n + count}

        {:del, items}, {same, hunks, {dels, inss}, o, n} ->
          count = length(items)
          {same, hunks, {dels ++ Enum.to_list(o..(o + count - 1)//1), inss}, o + count, n}

        {:ins, items}, {same, hunks, {dels, inss}, o, n} ->
          count = length(items)
          {same, hunks, {dels, inss ++ Enum.to_list(n..(n + count - 1)//1)}, o, n + count}
      end)

    {same, Enum.reverse(close(hunks, hunk))}
  end

  defp close(hunks, {[], []}), do: hunks
  defp close(hunks, hunk), do: [hunk | hunks]

  # Pass 2. Unchanged text that moved: pair in order of appearance, so
  # repeated blocks (two identical separators) stay distinct.
  defp match_moved(matches, hunks, old, new) do
    {removed, inserted} = leftovers(matches, hunks)
    by_text = Enum.group_by(removed, &Map.fetch!(old, &1).text)

    {matches, _} =
      Enum.reduce(inserted, {matches, by_text}, fn n, {matches, by_text} ->
        case Map.get(by_text, Map.fetch!(new, n).text) do
          [o | rest] -> {Map.put(matches, n, o), Map.put(by_text, Map.fetch!(new, n).text, rest)}
          _ -> {matches, by_text}
        end
      end)

    matches
  end

  # Pass 3.
  defp match_within_hunks(matches, hunks, old, new, threshold) do
    Enum.reduce(hunks, matches, fn hunk, matches ->
      {removed, inserted} = leftovers(matches, [hunk])
      pair(matches, removed, inserted, old, new, threshold)
    end)
  end

  # Pass 4.
  defp match_across_hunks(matches, hunks, old, new, threshold) do
    {removed, inserted} = leftovers(matches, hunks)
    pair(matches, removed, inserted, old, new, threshold)
  end

  defp leftovers(matches, hunks) do
    taken = matches |> Map.values() |> MapSet.new()

    {
      hunks |> Enum.flat_map(&elem(&1, 0)) |> Enum.reject(&MapSet.member?(taken, &1)),
      hunks |> Enum.flat_map(&elem(&1, 1)) |> Enum.reject(&Map.has_key?(matches, &1))
    }
  end

  # Greedy pairing, best score first; ties go to the earlier block, which is
  # what gives the first part of a split the ID.
  defp pair(matches, [], _inserted, _old, _new, _threshold), do: matches
  defp pair(matches, _removed, [], _old, _new, _threshold), do: matches

  defp pair(matches, removed, inserted, old, new, threshold) do
    candidates =
      for o <- removed,
          n <- inserted,
          score = similarity(Map.fetch!(old, o).text, Map.fetch!(new, n).text),
          score >= threshold,
          do: {-score, n, o}

    {matches, _taken} =
      candidates
      |> Enum.sort()
      |> Enum.reduce({matches, MapSet.new()}, fn {_score, n, o}, {matches, taken} ->
        if Map.has_key?(matches, n) or MapSet.member?(taken, o) do
          {matches, taken}
        else
          {Map.put(matches, n, o), MapSet.put(taken, o)}
        end
      end)

    matches
  end

  defp prefix?(a, b) do
    {short, long} = if length(a) <= length(b), do: {a, b}, else: {b, a}
    length(short) >= @min_prefix_words and List.starts_with?(long, short)
  end

  defp dice(a, b) do
    total = length(a) + length(b)
    shorter = min(length(a), length(b))

    cond do
      total == 0 -> 1.0
      # The score cannot exceed this bound; skip the diff when it is hopeless.
      2 * shorter / total < 0.2 -> 0.0
      true -> 2 * common(a, b) / total
    end
  end

  defp common(a, b) do
    a
    |> List.myers_difference(b)
    |> Enum.reduce(0, fn
      {:eq, items}, sum -> sum + length(items)
      _, sum -> sum
    end)
  end
end
