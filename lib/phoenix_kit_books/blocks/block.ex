defmodule PhoenixKitBooks.Blocks.Block do
  @moduledoc """
  One top-level block of a chapter: a paragraph, heading, list, quote, code
  block, figure, table and so on.

  `text` is the block's Markdown source exactly as written, without its marker
  line and without trailing blank lines. `id` is the UUIDv7 from the marker, or
  `nil` for a block that has none yet.
  """

  @enforce_keys [:text]
  defstruct [:id, :text, type: :other]

  @type type ::
          :paragraph
          | :heading
          | :list
          | :quote
          | :code
          | :figure
          | :table
          | :html
          | :break
          | :footnote
          | :other

  @type t :: %__MODULE__{id: String.t() | nil, text: String.t(), type: type()}
end
