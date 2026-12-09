defmodule PhoenixKitBooks.PreflightTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.{Formats, Preflight}

  # US Trade (6 × 9 in) with margins and nothing else, checked for KDP.
  defp settings(more \\ %{}) do
    "pdf"
    |> Formats.defaults("us")
    |> Map.merge(%{"printer" => "kdp", "print" => true})
    |> Map.merge(more)
  end

  defp facts(more \\ %{}) do
    Map.merge(
      %{pages: 200, images: [], missing: 0, full_page: false, texts: []},
      more
    )
  end

  defp checks(settings, facts), do: settings |> Preflight.findings(facts) |> Enum.map(& &1.check)

  test "a format that names no printer is not checked" do
    assert Preflight.findings(settings(%{"printer" => "none", "margins" => false}), facts()) == []
  end

  test "a book that keeps to the rules has no findings" do
    assert Preflight.findings(settings(), facts()) == []
  end

  test "the page must be a size the printer trims" do
    wide = settings(%{"size" => "custom", "width" => 250_000, "height" => 100_000})

    assert [%{check: :trim, side: :width, level: :error}, %{check: :trim, side: :height}] =
             wide |> Preflight.findings(facts()) |> Enum.filter(&(&1.check == :trim))

    # A4 and A5 are typed in millimetres and are within the range.
    for size <- ~w(a4 a5), do: assert(:trim not in checks(settings(%{"size" => size}), facts()))
  end

  test "the number of pages is within what the paper and the page take" do
    assert Preflight.page_range(settings()) == {24, 828}
    assert Preflight.page_range(settings(%{"paper" => "color"})) == {72, 600}
    assert Preflight.page_range(settings(%{"printer" => "none"})) == nil

    assert [%{check: :pages_few, have: 20, need: 24, level: :error}] =
             Preflight.findings(settings(), facts(%{pages: 20}))

    assert :pages_few in checks(settings(%{"paper" => "color"}), facts(%{pages: 60}))
    assert :pages_many in checks(settings(%{"paper" => "color"}), facts(%{pages: 601}))

    wide = %{"margin_inside" => 25_400}
    assert :pages_many not in checks(settings(wide), facts(%{pages: 828}))
    assert :pages_many in checks(settings(wide), facts(%{pages: 829}))
    assert :pages_many in checks(settings(Map.put(wide, "paper", "cream")), facts(%{pages: 777}))

    letter = Map.put(wide, "size", "letter")
    assert :pages_many in checks(settings(letter), facts(%{pages: 591}))
    assert :pages_many not in checks(settings(letter), facts(%{pages: 590}))
  end

  test "the inside margin grows with the book, the others with bleed" do
    thin = settings(%{"margin_inside" => 12_700})
    assert Preflight.findings(thin, facts(%{pages: 300})) == []

    assert [%{check: :margin, edge: :inside, have: 12_700, need: 15_875, pages: 301}] =
             Preflight.findings(thin, facts(%{pages: 301}))

    edge = settings(%{"margin_top" => 7_000})
    assert Preflight.findings(edge, facts()) == []

    bled = %{"bleed_outside" => 3_175, "bleed_top" => 3_175, "bleed_bottom" => 3_175}

    assert [%{check: :margin, edge: :top, need: 9_525}] =
             Preflight.findings(Map.merge(edge, bled), facts())

    assert checks(settings(%{"margins" => false}), facts()) == [:no_margins]
    assert checks(settings(%{"facing" => false}), facts()) == [:not_facing]
  end

  test "bleed is the printer's amount on three edges and none inside" do
    bled = %{"bleed_outside" => 3_175, "bleed_top" => 3_200, "bleed_bottom" => 3_175}
    assert Preflight.findings(settings(bled), facts(%{full_page: true})) == []

    assert [%{check: :bleed_inside}, %{check: :bleed, edge: :bottom, have: 5_000, need: 3_175}] =
             Preflight.findings(
               settings(Map.merge(bled, %{"bleed_inside" => 3_175, "bleed_bottom" => 5_000})),
               facts()
             )

    assert [%{check: :full_page_without_bleed, level: :warning}] =
             Preflight.findings(settings(), facts(%{full_page: true}))
  end

  test "the file is one for a printer, with every image in it" do
    assert [%{check: :not_print, level: :error}, %{check: :images_missing, count: 2}] =
             Preflight.findings(settings(%{"print" => false}), facts(%{missing: 2}))
  end

  test "an image is named once, where it is printed largest; small text is questioned" do
    images = [
      %{file: "a", page: 3, ppi: 250},
      %{file: "a", page: 9, ppi: 120},
      %{file: "b", page: 5, ppi: 300}
    ]

    assert [%{check: :image, page: 9, have: 120, need: 300, level: :warning}] =
             Preflight.findings(settings(), facts(%{images: images}))

    assert [%{check: :text, what: :caption, have: 6.8}] =
             Preflight.findings(settings(), facts(%{texts: [header: 8.4, caption: 6.8]}))
  end

  test "a cover is checked for artwork, its images and the spine one image was drawn for" do
    cover = %{
      artwork: true,
      resolutions: %{},
      spine: 15_000,
      bleed: 3_175,
      drawn: nil,
      pages: 262
    }

    found = &Preflight.findings(settings(), facts(%{cover: &1}))

    assert found.(cover) == []
    assert [%{check: :cover_unset, level: :warning}] = found.(%{cover | artwork: false})

    assert [%{check: :cover_image, slot: "back", have: 150}] =
             found.(%{cover | resolutions: %{"front" => 300, "back" => 150}})

    # Within what a fold may move, a little off, and an edge left bare.
    assert found.(%{cover | drawn: 16_000}) == []

    assert [%{check: :cover_spine, level: :warning, have: 12_000, need: 15_000, pages: 262}] =
             found.(%{cover | drawn: 12_000})

    assert [%{check: :cover_spine, level: :warning}] = found.(%{cover | drawn: 30_000})
    assert [%{check: :cover_spine, level: :error}] = found.(%{cover | drawn: 8_000})
  end

  test "errors come before warnings" do
    found = Preflight.findings(settings(%{"facing" => false}), facts(%{pages: 10}))
    assert Enum.map(found, & &1.level) == [:error, :warning]
  end
end
