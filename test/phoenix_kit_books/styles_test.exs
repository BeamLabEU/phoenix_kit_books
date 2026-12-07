defmodule PhoenixKitBooks.StylesTest do
  use PhoenixKitBooks.DataCase

  import PhoenixKitBooks.LiveCase, only: [fake_scope: 1, user_fixture: 0]

  alias PhoenixKitBooks.{Books, Layout, Styles}
  alias PhoenixKitBooks.Schemas.{Book, Member}
  alias PhoenixKitBooks.Test.Repo

  setup do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    %{scope: scope, book: book}
  end

  test "every option is a choice or a switch, and has a default it accepts" do
    assert Enum.sort(Styles.options()) == Enum.sort(Map.keys(Styles.defaults()))

    for option <- Styles.options() do
      default = Styles.defaults()[option]

      if Styles.switch?(option) do
        assert Styles.choices(option) == []
        assert is_boolean(default)
      else
        assert default in Styles.choices(option),
               "#{option} defaults to something it does not offer"
      end
    end

    assert Styles.choices("unknown") == []
  end

  describe "typefaces" do
    alias PhoenixKitBooks.Typesetter

    defp sample(font) do
      Typesetter.svg("""
      #set page(width: 12cm, height: 6cm)
      #set text(font: #{inspect(font)})
      Hamburgefonstiv *bold* _italic_ *_both_* Õö šž Привет, *мир* и _курсив_
      """)
    end

    test "the choices are the families listed, the headings' with one more" do
      fonts = Styles.fonts() |> Keyword.values() |> List.flatten()
      assert Styles.choices("font") == fonts
      assert Styles.choices("heading_font") == ["same" | fonts]
      assert fonts == Enum.uniq(fonts)
    end

    # Typst sets a family it does not have in its own, without an error.
    test "every family is one the typesetter has" do
      {:ok, fallback} = sample("No Such Family")
      assert {:ok, fallback} == sample("Libertinus Serif")

      for font <- Styles.choices("font"), font != "Libertinus Serif" do
        assert {:ok, set} = sample(font)
        refute set == fallback, "#{font} is not a family the typesetter has"
      end
    end

    test "every family shipped comes with its licence" do
      fonts = Application.app_dir(:phoenix_kit_books, "priv/fonts")

      for family <- File.ls!(fonts) do
        files = File.ls!(Path.join(fonts, family))
        assert "OFL.txt" in files, "#{family} has no licence"
        assert Enum.any?(files, &String.ends_with?(&1, ".ttf"))
      end
    end
  end

  describe "read/1" do
    test "a book that changed nothing has the built-in styles", %{book: book} do
      assert Styles.read(book) == Styles.defaults()
    end

    test "what is stored and holds, over the defaults" do
      stored = %{"size" => "12", "leading" => "huge", "hyphenate" => false, "font" => 7, "x" => 1}
      styles = Styles.read(%Book{settings: %{"styles" => stored}})

      assert styles["size"] == "12"
      assert styles["hyphenate"] == false
      assert styles["leading"] == "normal"
      assert styles["font"] == "Libertinus Serif"
      refute Map.has_key?(styles, "x")

      assert Styles.read(%Book{settings: nil}) == Styles.defaults()
      assert Styles.read(%Book{settings: %{"styles" => "broken"}}) == Styles.defaults()
    end
  end

  describe "cast/2" do
    test "takes what a form sent and keeps the rest" do
      assert {:ok, styles} =
               Styles.cast(Styles.defaults(), %{
                 "size" => "11",
                 "paragraphs" => "space",
                 "hyphenate" => "false",
                 "opening_number" => "true",
                 "not_an_option" => "x"
               })

      assert styles["size"] == "11"
      assert styles["paragraphs"] == "space"
      assert styles["hyphenate"] == false
      assert styles["opening_number"] == true
      assert styles["font"] == "Libertinus Serif"
      refute Map.has_key?(styles, "not_an_option")
    end

    test "names what it cannot take" do
      assert Styles.cast(Styles.defaults(), %{
               "size" => "72",
               "font" => "Comic Sans MS",
               "hyphenate" => "maybe",
               "align" => ["justify"]
             }) == {:error, {:style_fields, ["font", "size", "align", "hyphenate"]}}

      assert Styles.cast(Styles.defaults(), "x") == {:error, {:style_fields, []}}
    end
  end

  describe "put/3" do
    test "the owner's styles are stored beside the book's other settings", ctx do
      %{scope: scope, book: book} = ctx
      {:ok, book} = Layout.put(scope, book, Layout.defaults())
      {:ok, styles} = Styles.cast(Styles.read(book), %{"size" => "12", "align" => "left"})

      assert {:ok, stored} = Styles.put(scope, book, styles)
      assert stored.role == "owner"

      {:ok, fetched} = Books.fetch_book(scope, book.uuid)
      assert Styles.read(fetched) == styles
      assert fetched.settings["layout"] == Layout.defaults()
    end

    test "what is written is checked again, and only known options are kept", ctx do
      %{scope: scope, book: book} = ctx

      assert Styles.put(scope, book, Map.put(Styles.defaults(), "size", "72")) ==
               {:error, {:style_fields, ["size"]}}

      assert Styles.put(scope, book, nil) == {:error, {:style_fields, []}}

      assert {:ok, stored} = Styles.put(scope, book, %{"size" => "9", "junk" => "x"})
      assert stored.settings["styles"] == Map.put(Styles.defaults(), "size", "9")
    end

    test "only the owner changes them", %{scope: scope, book: book} do
      for role <- ["editor", "viewer"] do
        user = user_fixture()
        Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: role})
        member = fake_scope(user_uuid: user.uuid, email: user.email)
        assert Styles.put(member, book, Styles.defaults()) == {:error, :unauthorized}
      end

      stranger = user_fixture()

      assert Styles.put(fake_scope(user_uuid: stranger.uuid, email: stranger.email), book, %{}) ==
               {:error, :not_found}

      {:ok, _} = Books.trash_book(scope, book)
      assert Styles.put(scope, book, Styles.defaults()) == {:error, :not_found}
    end
  end
end
