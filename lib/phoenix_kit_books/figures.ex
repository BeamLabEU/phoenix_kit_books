defmodule PhoenixKitBooks.Figures do
  @moduledoc """
  The figure block: one image placed in a chapter's text.

  A figure is a `<Figure>` tag standing as a block of its own, and everything
  about it is in the tag, so it belongs to the text it is in: a revision, a
  variant or a translation of the chapter has its own caption, alt text,
  credit and placement, and may point at another file. Only the file is
  shared, in the book's media library.

      <Figure file="0199…" place="wide" alt="A map" credit="J. Smith">The **old** town</Figure>

  The caption is the tag's body, as one paragraph of Markdown. A figure with
  no caption closes itself (`<Figure file="…"/>`).

  `place` names how the figure sits on a page (`places/0`). What a name means
  in millimetres is each page size's business, so a new placement is a new
  name here and nothing else. A name this version does not know, and any
  attribute it does not know, is kept as it was written.

  Pure functions: nothing here reads the database.
  """

  @tag "Figure"
  @places ~w(inline wide page side)
  @default_place "inline"
  @max_length 2000

  @attrs ~S{(?:[^>"']|"[^"]*"|'[^']*')*?}
  @body ~S{(?:[^<]|<(?!/?Figure\b))*?}
  @figure ~S{<Figure\b(} <> @attrs <> ~S{)(?:/>|>(} <> @body <> ~S{)</Figure\s*>)}
  @one Regex.compile!(~S{\A} <> @figure <> ~S{\z}, "s")
  @every Regex.compile!(@figure, "s")
  @markup Regex.compile!(~S{<Figure\b} <> @attrs <> ~S{/?>|</Figure\s*>}, "s")
  @attr ~r/([A-Za-z_][\w.:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/

  defstruct file: nil, place: @default_place, alt: "", credit: "", caption: "", extra: []

  @type t :: %__MODULE__{
          file: String.t() | nil,
          place: String.t(),
          alt: String.t(),
          credit: String.t(),
          caption: String.t(),
          extra: [{String.t(), String.t()}]
        }

  @doc "The tag's name, as the editor must be told to keep it."
  @spec tag() :: String.t()
  def tag, do: @tag

  @doc "The placements an author may choose, the default first."
  @spec places() :: [String.t()]
  def places, do: @places

  @doc """
  The figure a piece of text is, when it is exactly one figure tag.

  `file` is `nil` when the tag names no file or something that is not a UUID.
  """
  @spec parse(term()) :: {:ok, t()} | :error
  def parse(text) when is_binary(text) do
    case Regex.run(@one, String.trim(text)) do
      [_, attrs] -> {:ok, from_parts(attrs, "")}
      [_, attrs, caption] -> {:ok, from_parts(attrs, caption)}
      nil -> :error
    end
  end

  def parse(_), do: :error

  defp from_parts(attr_source, caption) do
    attrs =
      for [_ | parts] <- Regex.scan(@attr, attr_source) do
        [key | values] = parts
        {key, values |> Enum.find("", &(&1 != "")) |> unescape()}
      end

    known = Map.new(attrs)

    %__MODULE__{
      file: uuid(known["file"]),
      place: present(known["place"], @default_place),
      alt: known["alt"] || "",
      credit: known["credit"] || "",
      caption: caption |> unescape() |> String.trim(),
      extra: Enum.reject(attrs, fn {key, _} -> key in ~w(file place alt credit) end)
    }
  end

  defp uuid(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp uuid(_), do: nil

  defp present(value, default) when value in [nil, ""], do: default
  defp present(value, _default), do: value

  @doc """
  The figure as its tag. An empty text and the default placement are left
  out, so the tag carries only what the author set.
  """
  @spec build(t()) :: String.t()
  def build(%__MODULE__{} = figure) do
    attrs =
      [
        {"file", figure.file || ""},
        {"place", if(figure.place == @default_place, do: "", else: figure.place)},
        {"alt", figure.alt},
        {"credit", figure.credit}
      ]
      |> Enum.reject(fn {_key, value} -> value == "" end)
      |> Kernel.++(figure.extra)
      |> Enum.map_join(fn {key, value} -> ~s( #{key}="#{escape(value)}") end)

    case caption(figure.caption) do
      "" -> "<#{@tag}#{attrs}/>"
      caption -> "<#{@tag}#{attrs}>#{caption}</#{@tag}>"
    end
  end

  # One paragraph. The same escapes as an attribute, so a caption can hold
  # `&lt;` and still cannot close the tag.
  defp caption(text), do: text |> String.trim() |> escape()

  @doc """
  The figure with what a details form sent: `caption`, `alt`, `credit` and
  `place`. A placement must be one of `places/0`, or the one the figure
  already had.
  """
  @spec cast(t(), term()) :: {:ok, t()} | {:error, :figure_details}
  def cast(%__MODULE__{} = figure, %{} = params) do
    texts = Map.take(params, ~w(caption alt credit))
    place = Map.get(params, "place", figure.place)

    if map_size(texts) == 3 and Enum.all?(Map.values(texts), &text?/1) and
         (place in @places or place == figure.place) do
      {:ok,
       %{
         figure
         | caption: String.trim(texts["caption"]),
           alt: String.trim(texts["alt"]),
           credit: String.trim(texts["credit"]),
           place: place
       }}
    else
      {:error, :figure_details}
    end
  end

  def cast(_figure, _params), do: {:error, :figure_details}

  defp text?(value) do
    is_binary(value) and String.valid?(value) and not String.contains?(value, <<0>>) and
      String.length(value) <= @max_length
  end

  @doc """
  The files the figures in a text point at, in reading order, each once. A
  tag inside a code span or a code block is a sample, not a figure.
  """
  @spec files(String.t()) :: [String.t()]
  def files(markdown) when is_binary(markdown) do
    @every
    |> Regex.scan(mask_code(markdown))
    |> Enum.map(fn [_, attrs | _] -> from_parts(attrs, "").file end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @doc """
  The text split into `{:text, markdown}` and `{:figure, tag}` pieces.

  A figure is carved out only when its tag starts a line and is not inside a
  code span or a fenced block. CommonMark would otherwise keep every
  following line, up to the next blank line, inside that HTML block.
  """
  @spec split_top_level(String.t()) :: [{:text, String.t()} | {:figure, String.t()}]
  def split_top_level(markdown) when is_binary(markdown) do
    code = code_ranges(markdown)

    ranges =
      @every
      |> Regex.scan(markdown, return: :index)
      |> Enum.map(fn [range | _] -> range end)
      |> Enum.filter(fn {start, len} ->
        line_start?(markdown, start) and line_end?(markdown, start + len) and
          not in_range?(start, code)
      end)

    carve(markdown, ranges, 0, [])
  end

  @doc """
  The text with each top-level figure standing on its own, a blank line on
  either side, so a heading after a figure stays a heading.
  """
  @spec separate(String.t()) :: String.t()
  def separate(markdown) when is_binary(markdown) do
    case split_top_level(markdown) do
      [{:text, _}] ->
        markdown

      parts ->
        parts
        |> Enum.map(fn
          {:figure, tag} -> tag
          {:text, text} -> text
        end)
        |> Enum.reject(&(&1 == ""))
        |> Enum.join("\n\n")
    end
  end

  @doc "A text without its figures' tags: their captions stay, as the words a reader meets."
  @spec prose(String.t()) :: String.t()
  def prose(text) when is_binary(text) do
    text =
      Regex.replace(@every, text, fn _full, _attrs, caption ->
        " " <> unescape(caption) <> " "
      end)

    Regex.replace(@markup, text, " ")
  end

  defp carve(markdown, [], from, acc) do
    rest = binary_part(markdown, from, byte_size(markdown) - from)
    Enum.reverse(prepend_text(acc, rest))
  end

  defp carve(markdown, [{start, len} | ranges], from, acc) do
    before = binary_part(markdown, from, start - from)
    tag = binary_part(markdown, start, len)
    carve(markdown, ranges, start + len, [{:figure, tag} | prepend_text(acc, before)])
  end

  defp prepend_text(acc, ""), do: acc
  defp prepend_text(acc, text), do: [{:text, text} | acc]

  defp line_start?(_markdown, 0), do: true

  defp line_start?(markdown, start) do
    binary_part(markdown, start - 1, 1) == "\n"
  end

  defp line_end?(markdown, finish) do
    rest = binary_part(markdown, finish, byte_size(markdown) - finish)
    Regex.match?(~r/\A[ \t]*(?:\r?\n|\z)/, rest)
  end

  defp in_range?(pos, ranges) do
    Enum.any?(ranges, fn {start, len} -> pos >= start and pos < start + len end)
  end

  # Fences are real ones: a run of backticks in a sentence is not a sample.
  # Inline code is masked as well, so a tag written as an example is kept.
  defp mask_code(markdown) do
    # `code_ranges/1` returns disjoint ranges in descending byte order, so
    # earlier byte offsets stay valid as each slice is blanked out.
    Enum.reduce(code_ranges(markdown), markdown, fn {start, len}, acc ->
      binary_part(acc, 0, start) <>
        String.duplicate(" ", len) <> binary_part(acc, start + len, byte_size(acc) - start - len)
    end)
  end

  # Disjoint byte ranges for fenced code blocks and inline code spans, in
  # descending order of start offset.
  defp code_ranges(markdown) do
    lines = String.split(markdown, "\n")
    total = length(lines)

    {ranges, open, _} =
      lines
      |> Enum.with_index(1)
      |> Enum.reduce({[], nil, 0}, fn {line, index}, {ranges, open, offset} ->
        finish = offset + byte_size(line)
        gap = if index < total, do: 1, else: 0

        {ranges, open} =
          cond do
            open && fence_close?(line, open) ->
              {start, _} = open
              {[{start, finish - start} | ranges], nil}

            open ->
              {ranges, open}

            opener = fence_open(line) ->
              {ranges, {offset, opener}}

            true ->
              {inline_code_ranges(line, offset) ++ ranges, nil}
          end

        {ranges, open, finish + gap}
      end)

    case open do
      {start, _} -> [{start, byte_size(markdown) - start} | ranges]
      nil -> ranges
    end
  end

  # CommonMark inline code spans on one line: N backticks close only with N
  # backticks, returned in descending byte order to match `code_ranges/1`.
  defp inline_code_ranges(line, offset) do
    ~r/`+/
    |> Regex.scan(line, return: :index)
    |> Enum.map(fn [range] -> range end)
    |> pair_backticks(offset, [])
  end

  defp pair_backticks([], _offset, acc), do: acc

  defp pair_backticks([{start, len} | rest], offset, acc) do
    case Enum.find_index(rest, fn {_pos, close_len} -> close_len == len end) do
      nil ->
        pair_backticks(rest, offset, acc)

      index ->
        {close_pos, _} = Enum.at(rest, index)
        range = {offset + start, close_pos + len - start}
        pair_backticks(Enum.drop(rest, index + 1), offset, [range | acc])
    end
  end

  defp fence_open(line) do
    case Regex.run(~r/\A {0,3}(`{3,}|~{3,})([^\r]*)\r?\z/, line) do
      [_, ticks, info] ->
        char = String.first(ticks)

        if char == "`" and String.contains?(info, "`"),
          do: nil,
          else: {char, String.length(ticks)}

      _ ->
        nil
    end
  end

  defp fence_close?(line, {_start, {char, len}}) do
    Regex.match?(
      ~r/\A {0,3}#{Regex.escape(String.duplicate(char, len))}[#{char}]*[ \t]*\r?\z/,
      line
    )
  end

  defp escape(value) do
    value
    |> String.replace(~r/\s+/, " ")
    |> String.replace("&", "&amp;")
    |> String.replace("\"", "&quot;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp unescape(value) do
    value
    |> String.replace("&quot;", "\"")
    |> String.replace("&#39;", "'")
    |> String.replace("&lt;", "<")
    |> String.replace("&gt;", ">")
    |> String.replace("&amp;", "&")
  end
end
