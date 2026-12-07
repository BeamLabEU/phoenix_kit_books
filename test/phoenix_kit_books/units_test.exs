defmodule PhoenixKitBooks.UnitsTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.Units

  test "shows micrometres in the system's unit without trailing zeros" do
    assert Units.show(148_000, "metric") == "148"
    assert Units.show(3_175, "metric") == "3.175"
    assert Units.show(152_400, "us") == "6"
    assert Units.show(3_175, "us") == "0.125"
    assert Units.show(0, "us") == "0"
  end

  test "parses a typed length, a comma as the decimal point" do
    assert Units.parse("148", "metric") == {:ok, 148_000}
    assert Units.parse(" 12,5 ", "metric") == {:ok, 12_500}
    assert Units.parse("0.125", "us") == {:ok, 3_175}
    assert Units.parse("8.5", "us") == {:ok, 215_900}
  end

  test "refuses what is not a length" do
    for text <- ["", "abc", "-1", "5mm", "1e99"],
        do: assert(Units.parse(text, "metric") == :error)

    assert Units.parse(nil, "metric") == :error
    assert Units.parse(%{}, "us") == :error
  end

  test "a length shown rounded in the other system does not move when saved again" do
    shown = Units.show(15_000, "us")
    assert shown == "0.5906"
    assert Units.parse(shown, "us") == {:ok, 15_001}
    assert Units.parse(shown, "us", 15_000) == {:ok, 15_000}
    assert Units.parse("0.6", "us", 15_000) == {:ok, 15_240}
    assert Units.show(148_000, "us") == "5.8268"
    assert Units.parse("5,8268", "us", 148_000) == {:ok, 148_000}
  end

  test "an unknown system is the default" do
    assert Units.cast("us") == "us"
    assert Units.cast(nil) == "metric"
    assert Units.abbreviation("us") == "in"
    assert Units.abbreviation("metric") == "mm"
  end
end
