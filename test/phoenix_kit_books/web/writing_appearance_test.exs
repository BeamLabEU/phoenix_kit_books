defmodule PhoenixKitBooks.Web.WritingAppearanceTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.Web.WritingAppearance

  describe "cast/1" do
    test "keeps known values of known settings" do
      chosen = %{"font" => "serif", "size" => "18", "spacing" => "1.8", "width" => "medium"}
      assert WritingAppearance.cast(chosen) == chosen
    end

    test "drops an unknown setting, an unknown value and the empty default" do
      assert WritingAppearance.cast(%{
               "font" => "Comic Sans; } body { display: none",
               "size" => "",
               "spacing" => 1.8,
               "width" => "wide",
               "colour" => "red"
             }) == %{"width" => "wide"}
    end

    test "anything that is not a map is no setting" do
      assert WritingAppearance.cast(nil) == %{}
      assert WritingAppearance.cast("serif") == %{}
    end
  end

  describe "to_leaf/1" do
    test "nothing chosen leaves every Leaf default in place" do
      assert WritingAppearance.to_leaf(%{}) == %{}
    end

    test "turns the choices into what Leaf's appearance attribute takes" do
      assert WritingAppearance.to_leaf(%{
               "font" => "mono",
               "size" => "20",
               "spacing" => "1.6",
               "width" => "narrow"
             }) == %{font_family: "mono", font_size: 20, line_height: 1.6, column_width: "56ch"}
    end

    test "Leaf accepts every value on offer" do
      for name <- ~w(font size spacing width),
          {_label, value} <- WritingAppearance.options(name) do
        leaf = WritingAppearance.to_leaf(%{name => value})
        assert map_size(Leaf.Appearance.normalize(leaf)) == map_size(leaf)
        assert map_size(leaf) == if(value == "", do: 0, else: 1)
      end
    end
  end

  test "every setting offers Leaf's default first" do
    for name <- ~w(font size spacing width) do
      assert [{_label, ""} | _] = WritingAppearance.options(name)
    end
  end
end
