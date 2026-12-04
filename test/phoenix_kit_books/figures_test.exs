defmodule PhoenixKitBooks.FiguresTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.{Blocks, Figures}

  @file_a "0199c0de-0000-7000-8000-00000000000a"
  @file_b "0199c0de-0000-7000-8000-00000000000b"

  describe "build/1 and parse/1" do
    test "a figure with every text comes back as it was" do
      figure = %Figures{
        file: @file_a,
        place: "wide",
        alt: ~s(A "map" of <the> town & port),
        credit: "J. Smith",
        caption: "The **old** town, 1 < 2"
      }

      tag = Figures.build(figure)
      assert tag =~ ~s(<Figure file="#{@file_a}" place="wide")
      assert {:ok, ^figure} = Figures.parse(tag)
    end

    test "the tag carries only what was set" do
      assert Figures.build(%Figures{file: @file_a}) == ~s(<Figure file="#{@file_a}"/>)

      assert Figures.build(%Figures{file: @file_a, caption: "Mainz"}) ==
               ~s(<Figure file="#{@file_a}">Mainz</Figure>)
    end

    test "a caption is one paragraph and cannot close the tag" do
      tag = Figures.build(%Figures{file: @file_a, caption: "One\n\ntwo </Figure><Figure/>"})
      refute tag =~ "\n"
      assert {:ok, %Figures{caption: "One two </Figure><Figure/>"}} = Figures.parse(tag)
      assert [_one] = Blocks.parse(tag)
    end

    test "an attribute and a placement this version does not know are kept" do
      tag = ~s(<Figure file="#{@file_a}" place="spread" web="video:abc"/>)
      assert {:ok, figure} = Figures.parse(tag)
      assert figure.place == "spread"
      assert figure.extra == [{"web", "video:abc"}]
      assert Figures.build(figure) == tag
    end

    test "a tag naming no file, or not a UUID, is a figure without one" do
      assert {:ok, %Figures{file: nil}} = Figures.parse("<Figure/>")
      assert {:ok, %Figures{file: nil}} = Figures.parse(~s(<Figure file="../etc"/>))
    end

    test "anything that is not exactly one figure is not a figure" do
      assert Figures.parse("Some text") == :error
      assert Figures.parse("") == :error
      assert Figures.parse(nil) == :error
      assert Figures.parse(~s(<Figure file="#{@file_a}"/> and more)) == :error

      assert Figures.parse(~s(<Figure file="#{@file_a}"/>\n\n<Figure file="#{@file_b}"/>)) ==
               :error
    end
  end

  describe "cast/2" do
    test "takes the form's texts and a known placement" do
      params = %{"caption" => " Mainz ", "alt" => "A press", "credit" => "", "place" => "page"}

      assert {:ok, %Figures{caption: "Mainz", alt: "A press", credit: "", place: "page"}} =
               Figures.cast(%Figures{file: @file_a}, params)
    end

    test "keeps the placement the figure had, known or not" do
      params = %{"caption" => "", "alt" => "", "credit" => "", "place" => "spread"}
      assert {:ok, _} = Figures.cast(%Figures{place: "spread"}, params)
      assert {:error, :figure_details} = Figures.cast(%Figures{}, params)
    end

    test "refuses a missing, overlong or non-text field" do
      ok = %{"caption" => "", "alt" => "", "credit" => "", "place" => "inline"}
      assert {:error, :figure_details} = Figures.cast(%Figures{}, Map.delete(ok, "alt"))
      assert {:error, :figure_details} = Figures.cast(%Figures{}, %{ok | "alt" => %{"a" => "b"}})

      assert {:error, :figure_details} =
               Figures.cast(%Figures{}, %{ok | "caption" => String.duplicate("a", 2001)})
    end
  end

  describe "in a chapter" do
    @chapter """
    The press stood in Mainz.

    <Figure file="#{@file_a}" alt="A press">The first press</Figure>

    It printed a Bible.

    <Figure file="#{@file_b}"/>

    `<Figure file="0199c0de-0000-7000-8000-00000000000c"/>` is how one is written.
    """

    test "files/1 lists the files figures point at, not a sample in code" do
      assert Figures.files(@chapter) == [@file_a, @file_b]
      assert Figures.files("No figures.") == []
    end

    test "prose/1 leaves the caption and drops the tag" do
      words = @chapter |> Figures.prose() |> String.split()
      assert "first" in words
      refute Enum.any?(words, &(&1 =~ "Figure" and &1 =~ "<"))
      refute Enum.any?(words, &(&1 =~ "alt="))
    end

    test "a figure is a block of its own and keeps its ID when its caption changes" do
      stored = @chapter |> Blocks.parse() |> Blocks.attach(@chapter) |> Blocks.dump()
      blocks = Blocks.parse(stored)
      assert length(blocks) == 5
      figure = Enum.at(blocks, 1)
      assert {:ok, %Figures{file: @file_a}} = Figures.parse(figure.text)

      edited = String.replace(@chapter, "The first press", "The very first press")
      assert Enum.at(Blocks.attach(blocks, edited), 1).id == figure.id
    end
  end
end
