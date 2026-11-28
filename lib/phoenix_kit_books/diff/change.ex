defmodule PhoenixKitBooks.Diff.Change do
  @moduledoc """
  What happened to one block between two versions of a chapter.

    * `:unchanged` - same text, same place;
    * `:moved` - same text, another place;
    * `:edited` - text changed; `words` holds the word-level diff, and `moved`
      says whether it also changed place;
    * `:added` - only in the new version (`old` is `nil`);
    * `:removed` - only in the old version (`new` is `nil`).

  `words` is a list of `{:eq | :del | :ins, text}`; joining the `:eq` and
  `:del` parts gives the old text, the `:eq` and `:ins` parts the new one.
  """

  @enforce_keys [:op, :id]
  defstruct [:op, :id, :type, :old, :new, moved: false, words: []]

  @type op :: :unchanged | :moved | :edited | :added | :removed

  @type t :: %__MODULE__{
          op: op(),
          id: String.t(),
          type: PhoenixKitBooks.Blocks.Block.type() | nil,
          old: String.t() | nil,
          new: String.t() | nil,
          moved: boolean(),
          words: [{:eq | :del | :ins, String.t()}]
        }
end
