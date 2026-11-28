defmodule PhoenixKitBooks.DiffTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.Blocks
  alias PhoenixKitBooks.Blocks.Block
  alias PhoenixKitBooks.Diff
  alias PhoenixKitBooks.Diff.Change

  # Markers only accept UUIDs, so the tests' one-letter IDs are padded into one.
  defp uuid(letter), do: "0193a7c2-5d1e-7b3a-9c41-00000000000" <> letter
  defp letter(uuid), do: String.last(uuid)

  defp stored(blocks) do
    blocks |> Enum.map(fn {id, text} -> %Block{id: uuid(id), text: text} end) |> Blocks.dump()
  end

  defp ops(changes), do: Enum.map(changes, &{&1.op, letter(&1.id)})

  @old [
    {"a", "# Title"},
    {"b", "The first press stood in Mainz."},
    {"c", "Paper came from the Rhine."},
    {"d", "The end."}
  ]

  test "identical versions are all unchanged" do
    changes = Diff.chapters(stored(@old), stored(@old))
    assert ops(changes) == [unchanged: "a", unchanged: "b", unchanged: "c", unchanged: "d"]
    refute Diff.changed?(changes)
  end

  test "an edited block carries a word diff that rebuilds both texts" do
    new = List.replace_at(@old, 1, {"b", "The first press stood in a house in Mainz."})
    changes = Diff.chapters(stored(@old), stored(new))

    assert ops(changes) == [unchanged: "a", edited: "b", unchanged: "c", unchanged: "d"]
    assert Diff.changed?(changes)

    %Change{words: words, old: old, new: new_text, moved: false, type: :paragraph} =
      Enum.at(changes, 1)

    assert {:ins, "a house in "} in words
    assert for({op, text} <- words, op != :ins, into: "", do: text) == old
    assert for({op, text} <- words, op != :del, into: "", do: text) == new_text
  end

  test "added and removed blocks, the removed one where it used to be" do
    new = [
      {"a", "# Title"},
      {"b", "The first press stood in Mainz."},
      {"e", "A new paragraph."},
      {"d", "The end."}
    ]

    changes = Diff.chapters(stored(@old), stored(new))

    assert ops(changes) == [
             unchanged: "a",
             unchanged: "b",
             removed: "c",
             added: "e",
             unchanged: "d"
           ]

    assert %Change{old: "Paper came from the Rhine.", new: nil} = Enum.at(changes, 2)
    assert %Change{old: nil, new: "A new paragraph."} = Enum.at(changes, 3)
  end

  test "a block removed from the top comes first" do
    changes = Diff.chapters(stored(@old), stored(tl(@old)))
    assert ops(changes) == [removed: "a", unchanged: "b", unchanged: "c", unchanged: "d"]
  end

  test "a moved block is reported once, and only it" do
    new = [
      {"a", "# Title"},
      {"c", "Paper came from the Rhine."},
      {"d", "The end."},
      {"b", "The first press stood in Mainz."}
    ]

    assert ops(Diff.chapters(stored(@old), stored(new))) == [
             unchanged: "a",
             unchanged: "c",
             unchanged: "d",
             moved: "b"
           ]
  end

  test "a block both moved and edited is edited with the moved flag" do
    new = [
      {"a", "# Title"},
      {"c", "Paper came from the Rhine."},
      {"d", "The end."},
      {"b", "The first press stood in Köln."}
    ]

    assert %Change{op: :edited, moved: true, old: "The first press stood in Mainz."} =
             stored(@old) |> Diff.chapters(stored(new)) |> List.last()
  end

  test "versions without IDs are matched by text" do
    old = "# Title\n\nThe first press stood in Mainz.\n\nThe end."
    new = "# Title\n\nThe first press stood in a house in Mainz.\n\nA new paragraph.\n\nThe end."

    assert [:unchanged, :edited, :added, :unchanged] ==
             old |> Diff.chapters(new) |> Enum.map(& &1.op)
  end

  test "empty versions" do
    assert Diff.chapters("", "") == []
    assert [%Change{op: :added}] = Diff.chapters("", "Text.")
    assert [%Change{op: :removed}] = Diff.chapters("Text.", "")
  end

  test "words/2 keeps whitespace so the parts rejoin exactly" do
    assert Diff.words("one two\nthree", "one  two\nfour")
           |> Enum.reject(&(elem(&1, 0) == :del))
           |> Enum.map_join(&elem(&1, 1)) ==
             "one  two\nfour"
  end
end
