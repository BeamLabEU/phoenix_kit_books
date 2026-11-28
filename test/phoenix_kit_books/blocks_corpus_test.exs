defmodule PhoenixKitBooks.BlocksCorpusTest.Corpus do
  @moduledoc """
  The corpus the block-ID matcher is tuned against: realistic edits to one
  chapter, each with the IDs the result must carry.

  A case is `{name, edit, expected}`. `edit` takes the chapter's texts keyed by
  letter and returns the new list of texts; `expected` lists, per new block,
  the letter whose ID it must keep, or `:new`.
  """

  @chapter [
    a: "# The First Press",
    b:
      "Gutenberg's first press stood in Mainz, in a house near the river. It was a converted wine press, and for the first months nobody outside the workshop knew what it was for.",
    c:
      "The type was cast from an alloy of lead, tin and antimony. Each letter was poured by hand into a mould, and a good caster could make several thousand in a day.",
    d: "***",
    e:
      "Paper came from mills up the Rhine. It was expensive, and the first sheets were proofed on the backs of old account books.",
    f: "![The press](assets/images/press.png)",
    g: "- movable type\n- oil-based ink\n- a screw press",
    h: "***",
    i:
      "By 1455 the Bible was finished. About 180 copies were printed, most on paper and some on vellum, and every one was sold before the last sheet dried."
  ]

  @new_paragraph "Ink was the last problem. Water-based ink ran off the metal, so the workshop boiled linseed oil with soot until it clung."

  def chapter, do: @chapter

  def cases do
    [
      {"untouched", &__MODULE__.keys(&1, ~w(a b c d e f g h i)a), ~w(a b c d e f g h i)a},
      {"typo fix in one paragraph",
       &__MODULE__.edit(&1, :b, fn t -> String.replace(t, "river", "cathedral") end),
       ~w(a b c d e f g h i)a},
      {"sentence appended",
       &__MODULE__.edit(&1, :e, fn t ->
         t <> " Nobody recorded what the bookkeepers thought of it."
       end), ~w(a b c d e f g h i)a},
      {"sentence removed",
       &__MODULE__.edit(&1, :c, fn t -> t |> String.split(". ") |> hd() |> Kernel.<>(".") end),
       ~w(a b c d e f g h i)a},
      {"heading retitled", &__MODULE__.edit(&1, :a, fn _ -> "# The First Press in Mainz" end),
       ~w(a b c d e f g h i)a},
      {"heading demoted", &__MODULE__.edit(&1, :a, fn _ -> "## The First Press" end),
       ~w(a b c d e f g h i)a},
      {"paragraph inserted", &__MODULE__.insert_after(&1, :c, [@new_paragraph]),
       ~w(a b c)a ++ [:new] ++ ~w(d e f g h i)a},
      {"paragraph deleted", &__MODULE__.keys(&1, ~w(a b d e f g h i)a), ~w(a b d e f g h i)a},
      {"paragraph moved down", &__MODULE__.keys(&1, ~w(a c d e b f g h i)a),
       ~w(a c d e b f g h i)a},
      {"figure moved up", &__MODULE__.keys(&1, ~w(a f b c d e g h i)a), ~w(a f b c d e g h i)a},
      {"two paragraphs swapped", &__MODULE__.keys(&1, ~w(a c b d e f g h i)a),
       ~w(a c b d e f g h i)a},
      {"identical separators keep their own IDs when one is deleted",
       &__MODULE__.keys(&1, ~w(a b c e f g h i)a), ~w(a b c e f g h i)a},
      {"moved and edited",
       fn c ->
         c
         |> __MODULE__.keys(~w(a c d e b f g h i)a)
         |> List.replace_at(4, String.replace(c[:b], "river", "cathedral"))
       end, ~w(a c d e b f g h i)a},
      {"split in the middle: the first part keeps the ID",
       fn c ->
         [head, tail] = String.split(c[:b], ". ", parts: 2)
         __MODULE__.replace(c, :b, [head <> ".", tail])
       end, [:a, :b, :new] ++ ~w(c d e f g h i)a},
      {"split near the start: the short first part still keeps the ID",
       fn c ->
         __MODULE__.replace(c, :i, [
           "By 1455 the Bible was finished.",
           String.replace(c[:i], "By 1455 the Bible was finished. ", "")
         ])
       end, ~w(a b c d e f g h i)a ++ [:new]},
      {"two paragraphs merged: the first one's ID survives",
       fn c ->
         c |> __MODULE__.keys(~w(a b d e f g h i)a) |> List.replace_at(1, c[:b] <> " " <> c[:c])
       end, ~w(a b d e f g h i)a},
      {"list item added", &__MODULE__.edit(&1, :g, fn t -> t <> "\n- rag paper" end),
       ~w(a b c d e f g h i)a},
      {"figure caption changed",
       &__MODULE__.edit(&1, :f, fn _ -> "![Gutenberg's press](assets/images/press.png)" end),
       ~w(a b c d e f g h i)a},
      {"paragraph rewritten from scratch is a new block",
       &__MODULE__.edit(&1, :e, fn _ -> @new_paragraph end),
       ~w(a b c d)a ++ [:new] ++ ~w(f g h i)a},
      {"heavy rewrite that keeps half the words keeps the ID",
       &__MODULE__.edit(&1, :c, fn _ ->
         "The type was cast from lead, tin and antimony in a hand mould. A skilled caster could pour several thousand letters in one day."
       end), ~w(a b c d e f g h i)a},
      {"edits in two places at once",
       fn c ->
         c
         |> __MODULE__.edit(:b, fn t -> String.replace(t, "months", "weeks") end)
         |> List.replace_at(8, String.replace(c[:i], "180", "one hundred and eighty"))
       end, ~w(a b c d e f g h i)a},
      {"edited paragraph next to a new one",
       fn c ->
         __MODULE__.replace(c, :c, [
           @new_paragraph,
           String.replace(c[:c], "several thousand", "four thousand")
         ])
       end, [:a, :b, :new] ++ ~w(c d e f g h i)a},
      {"everything deleted but the heading", &__MODULE__.keys(&1, [:a]), [:a]},
      {"chapter replaced wholesale", fn _ -> ["# Paper", @new_paragraph] end, [:new, :new]}
    ]
  end

  def keys(chapter, keys), do: Enum.map(keys, &Keyword.fetch!(chapter, &1))

  def edit(chapter, key, fun) do
    Enum.map(chapter, fn
      {^key, text} -> fun.(text)
      {_, text} -> text
    end)
  end

  def replace(chapter, key, texts) do
    Enum.flat_map(chapter, fn
      {^key, _} -> texts
      {_, text} -> [text]
    end)
  end

  def insert_after(chapter, key, texts) do
    Enum.flat_map(chapter, fn
      {^key, text} -> [text | texts]
      {_, text} -> [text]
    end)
  end
end

defmodule PhoenixKitBooks.BlocksCorpusTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.Blocks
  alias PhoenixKitBooks.Blocks.Block
  alias PhoenixKitBooks.BlocksCorpusTest.Corpus

  defp run(edit, opts \\ []) do
    old =
      Enum.map(Corpus.chapter(), fn {key, text} -> %Block{id: Atom.to_string(key), text: text} end)

    known = MapSet.new(old, & &1.id)

    old
    |> Blocks.attach(Enum.join(edit.(Corpus.chapter()), "\n\n"), opts)
    |> Enum.map(fn block ->
      if MapSet.member?(known, block.id), do: String.to_existing_atom(block.id), else: :new
    end)
  end

  for {{name, _edit, _expected}, index} <- Enum.with_index(Corpus.cases()) do
    test name do
      {_name, edit, expected} = Enum.at(Corpus.cases(), unquote(index))
      assert run(edit) == expected
    end
  end

  test "no ID is ever given to two blocks" do
    for {_name, edit, _expected} <- Corpus.cases() do
      kept = edit |> run() |> Enum.reject(&(&1 == :new))
      assert kept == Enum.uniq(kept)
    end
  end

  test "the default threshold sits inside the range the corpus accepts" do
    passing =
      for step <- 5..95//5,
          threshold = step / 100,
          Enum.all?(Corpus.cases(), fn {_, edit, expected} ->
            run(edit, threshold: threshold) == expected
          end) do
        threshold
      end

    assert Blocks.default_threshold() in passing
    assert List.first(passing) < Blocks.default_threshold()
    assert List.last(passing) > Blocks.default_threshold()
  end
end
