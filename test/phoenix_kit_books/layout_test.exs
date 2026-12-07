defmodule PhoenixKitBooks.LayoutTest do
  use PhoenixKitBooks.DataCase

  import PhoenixKitBooks.LiveCase, only: [fake_scope: 1, user_fixture: 0]

  alias PhoenixKitBooks.{Books, Formats, Layout}
  alias PhoenixKitBooks.Schemas.{Book, Member}
  alias PhoenixKitBooks.Test.Repo

  setup do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    %{scope: scope, book: book}
  end

  defp slot(layout, master, area, side, slot),
    do: layout["masters"][master][area][side][slot]

  describe "read/1" do
    test "a book that changed nothing has the built-in templates", %{book: book} do
      layout = Layout.read(book)

      assert layout == Layout.defaults()
      assert slot(layout, "body", "header", "verso", "left") == %{"kind" => "title"}
      assert slot(layout, "body", "header", "recto", "right") == %{"kind" => "chapter"}
      assert slot(layout, "body", "footer", "recto", "center") == %{"kind" => "page"}
      assert slot(layout, "opening", "header", "recto", "right") == %{"kind" => "none"}
      assert slot(layout, "opening", "footer", "verso", "center") == %{"kind" => "page"}
    end

    test "every slot is present whatever is stored, and what does not hold is the default" do
      stored = %{
        "masters" => %{
          "body" => %{
            "header" => %{
              "verso" => %{"left" => %{"kind" => "author"}, "center" => %{"kind" => "nonsense"}},
              "recto" => "not a map"
            },
            "footer" => %{"verso" => %{"left" => %{"kind" => "text", "text" => 7}}}
          },
          "unknown" => %{}
        }
      }

      layout = Layout.read(%Book{settings: %{"layout" => stored}})

      assert slot(layout, "body", "header", "verso", "left") == %{"kind" => "author"}
      assert slot(layout, "body", "header", "verso", "center") == %{"kind" => "none"}
      assert slot(layout, "body", "header", "recto", "right") == %{"kind" => "chapter"}
      assert slot(layout, "body", "footer", "verso", "left") == %{"kind" => "none"}
      assert Map.keys(layout["masters"]) == ["body", "opening"]

      assert Layout.read(%Book{settings: nil}) == Layout.defaults()
      assert Layout.read(%Book{settings: %{"layout" => "broken"}}) == Layout.defaults()
    end
  end

  describe "cast/3" do
    test "changes the slots a form sent and keeps the rest" do
      params = %{
        "header" => %{
          "recto" => %{
            "left" => %{"kind" => "text", "text" => "  Proof copy  "},
            "right" => %{"kind" => "page", "text" => "ignored"}
          }
        }
      }

      assert {:ok, layout} = Layout.cast(Layout.defaults(), "body", params)

      assert slot(layout, "body", "header", "recto", "left") ==
               %{"kind" => "text", "text" => "Proof copy"}

      assert slot(layout, "body", "header", "recto", "right") == %{"kind" => "page"}
      assert slot(layout, "body", "header", "verso", "left") == %{"kind" => "title"}
      assert layout["masters"]["opening"] == Layout.defaults()["masters"]["opening"]
    end

    test "refuses a template, a kind or a text it cannot take" do
      bad = fn slot -> %{"footer" => %{"verso" => %{"center" => slot}}} end
      defaults = Layout.defaults()

      assert Layout.cast(defaults, "cover", %{}) == {:error, :layout_fields}
      assert Layout.cast(defaults, "body", "x") == {:error, :layout_fields}

      assert Layout.cast(defaults, "body", bad.(%{"kind" => "script"})) ==
               {:error, :layout_fields}

      assert Layout.cast(defaults, "body", bad.(%{"text" => "no kind"})) ==
               {:error, :layout_fields}

      assert Layout.cast(defaults, "body", bad.("page")) == {:error, :layout_fields}

      for text <- [String.duplicate("a", 201), "nul" <> <<0>>, <<255>>, 5] do
        assert Layout.cast(defaults, "body", bad.(%{"kind" => "text", "text" => text})) ==
                 {:error, :layout_fields}
      end
    end
  end

  describe "put/3" do
    test "the owner's templates are stored beside the book's other settings", ctx do
      %{scope: scope, book: book} = ctx
      {:ok, book} = Formats.set_units(scope, book, "us")

      {:ok, layout} =
        Layout.cast(Layout.read(book), "opening", %{
          "footer" => %{"recto" => %{"center" => %{"kind" => "none"}}}
        })

      assert {:ok, stored} = Layout.put(scope, book, layout)
      assert stored.role == "owner"
      assert DateTime.compare(stored.updated_at, book.updated_at) != :lt

      {:ok, fetched} = Books.fetch_book(scope, book.uuid)
      assert Layout.read(fetched) == layout

      assert slot(Layout.read(fetched), "opening", "footer", "recto", "center") == %{
               "kind" => "none"
             }

      assert Formats.units(fetched) == "us"
    end

    test "what is written is checked again", %{scope: scope, book: book} do
      broken =
        put_in(Layout.defaults(), ["masters", "body", "header", "verso", "left"], %{"kind" => "x"})

      assert Layout.put(scope, book, broken) == {:error, :layout_fields}
      assert Layout.put(scope, book, %{}) == {:error, :layout_fields}
      assert Layout.put(scope, book, nil) == {:error, :layout_fields}

      # A template the layout leaves out is the default one.
      assert {:ok, stored} = Layout.put(scope, book, %{"masters" => %{}})
      assert Layout.read(stored) == Layout.defaults()
    end

    test "only the owner changes them", %{scope: scope, book: book} do
      for role <- ["editor", "viewer"] do
        user = user_fixture()
        Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: role})
        member = fake_scope(user_uuid: user.uuid, email: user.email)
        assert Layout.put(member, book, Layout.defaults()) == {:error, :unauthorized}
      end

      stranger = user_fixture()
      scope_of_stranger = fake_scope(user_uuid: stranger.uuid, email: stranger.email)
      assert Layout.put(scope_of_stranger, book, Layout.defaults()) == {:error, :not_found}

      {:ok, _} = Books.trash_book(scope, book)
      assert Layout.put(scope, book, Layout.defaults()) == {:error, :not_found}
    end
  end
end
