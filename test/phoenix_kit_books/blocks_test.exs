defmodule PhoenixKitBooks.BlocksTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.Blocks
  alias PhoenixKitBooks.Blocks.Block

  @id_a "0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57"
  @id_b "0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d58"

  @every_block """
  # The First Press

  Gutenberg's first press stood in Mainz.
  It was a converted wine press.

  - movable type
  - oil-based ink

    with a second paragraph in the item

  1. cast
  2. set

  > A quote
  >
  > over two paragraphs.

  ```elixir
  x = 1

  <!--b:0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57-->
  y = 2
  ```

  ![The press](assets/images/press.png)

  | Year | Event |
  |------|-------|
  | 1450 | Press |

  ***

  <div class="note">
  raw html
  </div>

  A claim with a footnote[^1] and a [reference link][mainz].

  [^1]: The note.

      Its second paragraph.

  [mainz]: https://example.com/mainz

      indented code

  Setext heading
  --------------

  - [ ] a task
  """

  describe "parse/1" do
    test "splits a chapter into its top-level blocks with types" do
      blocks = Blocks.parse(@every_block)

      assert Enum.map(blocks, & &1.type) == [
               :heading,
               :paragraph,
               :list,
               :list,
               :quote,
               :code,
               :figure,
               :table,
               :break,
               :html,
               :paragraph,
               :footnote,
               :code,
               :heading,
               :list
             ]

      assert Enum.all?(blocks, &is_nil(&1.id))
    end

    test "keeps each block's source byte for byte" do
      blocks = Blocks.parse(@every_block)

      assert Enum.at(blocks, 1).text ==
               "Gutenberg's first press stood in Mainz.\nIt was a converted wine press."

      assert Enum.at(blocks, 2).text ==
               "- movable type\n- oil-based ink\n\n  with a second paragraph in the item"

      assert Enum.at(blocks, 5).text =~ "x = 1\n\n<!--b:"
      assert Blocks.to_markdown(blocks) == @every_block
    end

    test "a link reference definition stays with the block above it" do
      blocks = Blocks.parse(@every_block)
      footnote = Enum.find(blocks, &(&1.type == :footnote))
      assert footnote.text =~ "[mainz]: https://example.com/mainz"
    end

    test "reads IDs from marker lines and drops the markers" do
      stored = """
      <!--b:#{@id_a}-->
      # Title

      <!--b:#{@id_b}-->
      A paragraph.
      """

      assert [
               %Block{id: @id_a, type: :heading, text: "# Title"},
               %Block{id: @id_b, type: :paragraph, text: "A paragraph."}
             ] = Blocks.parse(stored)
    end

    test "a marker right under a paragraph or a list still starts a new block" do
      stored = "First.\n<!--b:#{@id_a}-->\nSecond.\n\n- item\n<!--b:#{@id_b}-->\nThird."

      assert [
               %Block{id: nil, text: "First."},
               %Block{id: @id_a, text: "Second."},
               %Block{id: nil, text: "- item"},
               %Block{id: @id_b, text: "Third."}
             ] = Blocks.parse(stored)
    end

    test "a repeated ID is kept only on its first block" do
      stored = "<!--b:#{@id_a}-->\nOne.\n\n<!--b:#{@id_a}-->\nTwo."
      assert [%Block{id: @id_a}, %Block{id: nil, text: "Two."}] = Blocks.parse(stored)
    end

    test "a marker with no block under it is dropped" do
      stored = "<!--b:#{@id_a}-->\n<!--b:#{@id_b}-->\nOne.\n\n<!--b:#{@id_a}-->\n"
      assert [%Block{id: @id_b, text: "One."}] = Blocks.parse(stored)
    end

    test "an ordinary HTML comment is a block, not a marker" do
      assert [%Block{type: :html, text: "<!-- todo: check the date -->"}, %Block{}] =
               Blocks.parse("<!-- todo: check the date -->\n\nText.")
    end

    test "normalises CRLF and blank-line runs, and handles empty input" do
      assert Blocks.parse("") == []
      assert Blocks.parse("\n\n  \n") == []

      assert [%Block{text: "One\ntwo."}, %Block{text: "Three."}] =
               Blocks.parse("\r\n\r\nOne\r\ntwo.\r\n\r\n\r\n\r\nThree.\r\n")
    end
  end

  describe "dump/1 and the round trip" do
    test "standalone and leading link definitions survive save, reload and resave" do
      for suffix <- ["", "\nSee [source].\n"] do
        markdown = "[source]: https://example.com\n" <> suffix
        blocks = Blocks.attach([], markdown)
        stored = Blocks.dump(blocks)
        loaded = Blocks.parse(stored)
        assert Blocks.to_markdown(loaded) == markdown
        assert loaded == blocks
        assert Blocks.dump(Blocks.attach(loaded, markdown)) == stored
      end
    end

    test "dump then parse returns the same blocks" do
      blocks = Blocks.attach([], @every_block)
      assert Enum.all?(blocks, &is_binary(&1.id))
      assert blocks |> Blocks.dump() |> Blocks.parse() == blocks
    end

    test "saving an untouched chapter changes nothing" do
      stored = [] |> Blocks.attach(@every_block) |> Blocks.dump()

      loaded = Blocks.parse(stored)
      editor_text = Blocks.to_markdown(loaded)
      saved = loaded |> Blocks.attach(editor_text) |> Blocks.dump()

      assert saved == stored
    end

    test "new IDs are UUIDv7 and unique" do
      ids = [] |> Blocks.attach(@every_block) |> Enum.map(& &1.id)
      assert ids == Enum.uniq(ids)

      assert Enum.all?(
               ids,
               &(&1 =~ ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/)
             )
    end

    test "markers in the edited text are ignored" do
      old = [%Block{id: @id_a, text: "One.", type: :paragraph}]
      assert [%Block{id: @id_a}] = Blocks.attach(old, "<!--b:#{@id_b}-->\nOne.")
    end
  end

  describe "similarity/2" do
    test "orders identical, split head, edit and unrelated" do
      text = "Gutenberg's first press stood in Mainz, in a house near the river."
      assert Blocks.similarity(text, text) == 1.0
      assert Blocks.similarity(text, "Gutenberg's first press stood in Mainz,") == 0.99
      assert Blocks.similarity(text, String.replace(text, "river", "cathedral")) > 0.8

      assert Blocks.similarity(text, "Paper reached Europe through Spain in the twelfth century.") <
               0.3
    end

    test "compares short texts by grapheme" do
      assert Blocks.similarity("## Mainz", "## Mainz, 1450") > 0.7
      assert Blocks.similarity("活字印刷術の発明", "活字印刷術の発明と普及") > 0.7
    end
  end
end
