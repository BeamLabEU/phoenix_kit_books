defmodule PhoenixKitBooks.Units do
  @moduledoc """
  A book's lengths, in the system its author works in.

  Every length is stored as whole micrometres, whichever system the book
  shows. A book set to `"metric"` reads and writes millimetres, one set to
  `"us"` inches. Pure functions.
  """

  @systems ~w(metric us)
  @per_unit %{"metric" => 1_000, "us" => 25_400}
  @decimals %{"metric" => 3, "us" => 4}

  @type system :: String.t()

  @doc "The systems a book may use, the default first."
  @spec systems() :: [system()]
  def systems, do: @systems

  @doc "The system for a stored value: the default for anything unknown."
  @spec cast(term()) :: system()
  def cast(system) when system in @systems, do: system
  def cast(_), do: hd(@systems)

  @doc "The unit's short name: `mm` or `in`."
  @spec abbreviation(system()) :: String.t()
  def abbreviation("us"), do: "in"
  def abbreviation(_), do: "mm"

  @doc "Micrometres as a number in the system's unit, without trailing zeros."
  @spec show(integer(), system()) :: String.t()
  def show(micrometres, system) when is_integer(micrometres) do
    system = cast(system)

    text =
      (micrometres / @per_unit[system]) |> :erlang.float_to_binary(decimals: @decimals[system])

    text |> String.trim_trailing("0") |> String.trim_trailing(".")
  end

  @doc """
  A typed length as micrometres. A comma is taken as a decimal point; a
  negative number, or anything that is not a number, is `:error`.
  """
  @spec parse(term(), system()) :: {:ok, non_neg_integer()} | :error
  def parse(text, system) when is_binary(text) do
    case text |> String.trim() |> String.replace(",", ".") |> Float.parse() do
      {number, ""} when number >= 0 and number < 100_000 ->
        {:ok, round(number * @per_unit[cast(system)])}

      _ ->
        :error
    end
  end

  def parse(_text, _system), do: :error

  @doc """
  A typed length, keeping `stored` when the text is what `stored` is shown
  as. A length kept in one system and shown rounded in the other would
  otherwise move a little every time its form is saved.
  """
  @spec parse(term(), system(), integer() | nil) :: {:ok, non_neg_integer()} | :error
  def parse(text, system, stored) when is_integer(stored) and is_binary(text) do
    # A comma is a decimal point here too, or the comma spelling of a rounded
    # inch value would miss the match and move by a micrometre.
    shown = text |> String.trim() |> String.replace(",", ".")
    if shown == show(stored, system), do: {:ok, stored}, else: parse(text, system)
  end

  def parse(text, system, _stored), do: parse(text, system)
end
