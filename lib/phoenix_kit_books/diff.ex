defmodule PhoenixKitBooks.Diff do
  @moduledoc """
  Prose diffs: two versions of a chapter compared block by block, then word by
  word inside each edited block.

  Pure functions over Markdown strings; no git and no database.
  """

  alias PhoenixKitBooks.Blocks
  alias PhoenixKitBooks.Diff.Change

  @doc """
  Compares two versions of a chapter.

  Blocks are matched by the IDs in their marker lines. The result lists the new
  version's blocks in order, with each removed block placed after the block it
  used to follow.

  When either version has a block without an ID (a file written by hand, or
  before its first save), the versions are matched by text instead, with the
  same rules `PhoenixKitBooks.Blocks.attach/3` uses on save.
  """
  @spec chapters(String.t(), String.t()) :: [Change.t()]
  def chapters(old_markdown, new_markdown)
      when is_binary(old_markdown) and is_binary(new_markdown) do
    {old, new} = with_ids(Blocks.parse(old_markdown), Blocks.parse(new_markdown))

    old_by_id = Map.new(old, &{&1.id, &1})
    new_ids = MapSet.new(new, & &1.id)
    in_place = in_place(old, new, old_by_id, new_ids)
    removed = removed_by_anchor(old, new_ids)

    changes =
      Enum.flat_map(new, fn block ->
        [change(Map.get(old_by_id, block.id), block, in_place) | Map.get(removed, block.id, [])]
      end)

    Map.get(removed, :start, []) ++ changes
  end

  @doc "True when the list holds anything but unchanged blocks."
  @spec changed?([Change.t()]) :: boolean()
  def changed?(changes), do: Enum.any?(changes, &(&1.op != :unchanged))

  @doc """
  The word-level diff of two texts, as `{:eq | :del | :ins, text}` parts.

  Whitespace runs are tokens of their own, so the parts join back into the
  exact texts.
  """
  @spec words(String.t(), String.t()) :: [{:eq | :del | :ins, String.t()}]
  def words(old, new) when is_binary(old) and is_binary(new) do
    old
    |> tokens()
    |> List.myers_difference(tokens(new))
    |> Enum.map(fn {op, tokens} -> {op, Enum.join(tokens)} end)
  end

  defp tokens(text), do: Regex.split(~r/\s+/u, text, include_captures: true, trim: true)

  defp with_ids(old, new) do
    if Enum.all?(old ++ new, & &1.id) do
      {old, new}
    else
      old =
        old
        |> Enum.with_index()
        |> Enum.map(fn {block, index} -> %{block | id: block.id || "old-#{index}"} end)

      counter = :counters.new(1, [])

      generator = fn ->
        :counters.add(counter, 1, 1)
        "new-#{:counters.get(counter, 1)}"
      end

      {old, Blocks.attach(old, Blocks.to_markdown(new), generator: generator)}
    end
  end

  # IDs present in both versions that kept their relative order: the longest
  # common subsequence of the two ID orders. Shared IDs outside it have moved.
  defp in_place(old, new, old_by_id, new_ids) do
    old_order = for block <- old, MapSet.member?(new_ids, block.id), do: block.id
    new_order = for block <- new, Map.has_key?(old_by_id, block.id), do: block.id

    old_order
    |> List.myers_difference(new_order)
    |> Enum.flat_map(fn
      {:eq, ids} -> ids
      _ -> []
    end)
    |> MapSet.new()
  end

  # Removed blocks keyed by the ID of the nearest surviving block above them
  # in the old version, or `:start`.
  defp removed_by_anchor(old, new_ids) do
    {removed, _anchor} =
      Enum.reduce(old, {%{}, :start}, fn block, {removed, anchor} ->
        if MapSet.member?(new_ids, block.id) do
          {removed, block.id}
        else
          change = %Change{op: :removed, id: block.id, type: block.type, old: block.text}
          {Map.update(removed, anchor, [change], &(&1 ++ [change])), anchor}
        end
      end)

    removed
  end

  defp change(nil, block, _in_place) do
    %Change{op: :added, id: block.id, type: block.type, new: block.text}
  end

  defp change(old, block, in_place) do
    moved = not MapSet.member?(in_place, block.id)

    base = %Change{
      op: :unchanged,
      id: block.id,
      type: block.type,
      old: old.text,
      new: block.text,
      moved: moved
    }

    cond do
      old.text != block.text -> %{base | op: :edited, words: words(old.text, block.text)}
      moved -> %{base | op: :moved}
      true -> base
    end
  end
end
