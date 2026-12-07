defmodule PhoenixKitBooks.Typst.EmitterTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.{Blocks, Typesetter}
  alias PhoenixKitBooks.Typst.Emitter

  # What the document defines around a chapter, reduced to what makes the
  # emitter's output a document of its own.
  @prelude """
  #let pkb-block(id, body) = body
  #let pkb-break() = line(length: 20%)
  #let pkb-figure(place: "inline", credit: [], caption) = figure(rect(), caption: caption)
  """

  defp emit(markdown), do: [] |> Blocks.attach(markdown) |> Emitter.chapter()

  defp typesets?(markdown) do
    match?({:ok, [_ | _]}, Typesetter.svg(@prelude <> emit(markdown)))
  end

  describe "text/1" do
    test "escapes every character Typst's markup reads" do
      assert Emitter.text("#let x = $1 *b* _i_ `c` <l> @r [a] ~ // \\") ==
               "\\#let x \\= \\$1 \\*b\\* \\_i\\_ \\`c\\` \\<l\\> \\@r \\[a\\] \\~ \\/\\/ \\\\"
    end

    test "leaves quotes, dashes and the ellipsis for Typst to set" do
      assert Emitter.text(~s("It's" -- so --- far...)) == ~s("It's" -- so --- far...)
    end

    test "a line cannot open a list or a soft hyphen" do
      assert Emitter.text("- not an item") == "\\- not an item"
      assert Emitter.text("1984. A year") == "1984\\. A year"
      assert Emitter.text("+ plus") == "\\+ plus"
      assert Emitter.text("a-?b") == "a\\-?b"
    end

    test "drops control characters" do
      assert Emitter.text("a\u0000b\u0007c") == "abc"
    end
  end

  describe "string/1" do
    test "is a literal that cannot end early" do
      assert Emitter.string(~s(a"b\\c\nd)) == ~s("a\\"b\\\\c\\nd")
    end
  end

  describe "chapter/2" do
    test "wraps each block in its ID" do
      [first, second] = blocks = Blocks.attach([], "One.\n\nTwo.\n")

      assert Emitter.chapter(blocks) ==
               ~s|#pkb-block("#{first.id}")[One.]\n\n#pkb-block("#{second.id}")[Two.]\n\n|
    end

    test "a block without an ID is written bare" do
      assert Emitter.chapter(Blocks.parse("Plain.\n")) == "Plain.\n\n"
    end

    test "a Markdown heading is one level under the chapter's title" do
      assert emit("# Top\n") =~ "#heading(level: 2)[Top];"
      assert emit("### Deep\n") =~ "#heading(level: 4)[Deep];"
    end

    test "inline marks become function calls that end where they should" do
      source = emit("*a*(b) **c** ~~d~~ `e#f`\n")

      assert source =~ "#emph[a];(b)"
      assert source =~ "#strong[c];"
      assert source =~ "#strike[d];"
      assert source =~ ~s|#raw("e#f");|
    end

    test "a link's address is a string, and an empty one is left out" do
      assert emit("[a](https://example.com/x_y)\n") =~ ~s|#link("https://example.com/x_y")[a];|
      refute emit("[a]()\n") =~ "#link"
    end

    test "a reference link finds its definition in another block" do
      source = emit("See [the press][press].\n\nMore.\n\n[press]: https://example.com/press\n")
      assert source =~ ~s|#link("https://example.com/press")[the press];|
    end

    test "a footnote is set where it is referred to, and its definition is not a block" do
      source = emit("Text.[^n]\n\n[^n]: The *note*.\n")

      assert source =~ "Text.#footnote[The #emph[note];.];"
      assert length(String.split(source, "#pkb-block(")) == 2
    end

    test "lists, a quotation, a code block, a table and a break" do
      source =
        emit("""
        - one
        - two

        3. three

        > quoted

        ```elixir
        IO.puts("hi")
        ```

        | A | B |
        |---|:-:|
        | 1 | 2 |

        ---
        """)

      assert source =~ "#list(tight: true, [one], [two]);"
      assert source =~ "#enum(start: 3, tight: true, [three]);"
      assert source =~ "#quote(block: true)[quoted];"
      assert source =~ ~s|#raw(block: true, lang: "elixir", "IO.puts(\\"hi\\")");|

      assert source =~
               "#table(columns: 2, align: (left, center,), table.header([A], [B]), [1], [2]);"

      assert source =~ "#pkb-break();"
    end

    test "a figure is a placeholder with its caption and credit" do
      source =
        emit(
          ~s|<Figure file="0193a7c2-5d1e-7b3a-9c41-2f6e8a1b0d57" place="wide" credit="A & B">A #caption</Figure>\n|
        )

      assert source =~ ~s|#pkb-figure(place: "wide", credit: [A & B])[A \\#caption];|
    end

    test "raw HTML is left out" do
      assert emit("<div>x</div>\n") == ""
      refute emit("a <span>b</span> c\n") =~ "span"
    end
  end

  describe "what a manuscript cannot do" do
    test "text that looks like code is typeset as text" do
      assert typesets?("""
             #let x = read("/etc/passwd") #import "@preview/x:1.0.0" $ x^2 $ <label> @ref
             // comment /* open
             ] ) } \\ * _ ` ~ = + - / "quote' <% System.halt() %>

             - #panic("no")
             1. [unclosed

             | a # | b ] |
             |-----|-----|
             | `c"` | *d |

             ```
             <%= System.halt() %> " \\ #panic("no")
             ```

             [link](javascript:alert(1)) [l2](<a "b">) ![img](x "ti#tle")
             """)
    end

    test "a function call in the text does not run" do
      # `panic` would fail the typesetting if it ran.
      assert typesets?(~s|#panic("ran")\n\n`#panic("ran")`\n\n[#panic](x)\n|)
    end
  end
end
