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
  @figure ~S{<Figure\b(} <> @attrs <> ~S{)(?:/>|>(.*?)</Figure\s*>)}
  @one Regex.compile!(~S{\A} <> @figure <> ~S{\z}, "s")
  @every Regex.compile!(@figure, "s")
  @markup Regex.compile!(~S{<Figure\b} <> @attrs <> ~S{/?>|</Figure\s*>}, "s")
  @attr ~r/([A-Za-z_][\w.:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)')/
  @code ~r/```.*?```|`[^`\n]*`/s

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
      caption: caption |> String.trim() |> String.replace("&lt;", "<"),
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

  # One paragraph, and nothing in it that could close the tag or open another.
  defp caption(text) do
    text |> String.replace(~r/\s+/, " ") |> String.trim() |> String.replace("<", "&lt;")
  end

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

  defp text?(value),
    do: is_binary(value) and String.valid?(value) and String.length(value) <= @max_length

  @doc """
  The files the figures in a text point at, in reading order, each once. A
  tag inside a code span or a code block is a sample, not a figure.
  """
  @spec files(String.t()) :: [String.t()]
  def files(markdown) when is_binary(markdown) do
    @every
    |> Regex.scan(Regex.replace(@code, markdown, ""))
    |> Enum.map(fn [_, attrs | _] -> from_parts(attrs, "").file end)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  @doc "A text without its figures' tags: their captions stay, as the words a reader meets."
  @spec prose(String.t()) :: String.t()
  def prose(text) when is_binary(text), do: Regex.replace(@markup, text, " ")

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
