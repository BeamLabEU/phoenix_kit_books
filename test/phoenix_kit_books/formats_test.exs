defmodule PhoenixKitBooks.FormatsTest do
  use PhoenixKitBooks.DataCase

  import PhoenixKitBooks.LiveCase, only: [fake_scope: 1, user_fixture: 0]

  alias PhoenixKitBooks.{Books, Formats}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    %{scope: scope, book: book}
  end

  defp member(book, role) do
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: role})
    fake_scope(user_uuid: user.uuid, email: user.email)
  end

  describe "units" do
    test "a book is metric until its owner says otherwise", %{scope: scope, book: book} do
      assert Formats.units(book) == "metric"
      assert {:ok, book} = Formats.set_units(scope, book, "us")
      assert Formats.units(book) == "us"
      {:ok, stored} = Books.fetch_book(scope, book.uuid)
      assert Formats.units(stored) == "us"
      assert {:error, {:format_fields, ["units"]}} = Formats.set_units(scope, book, "furlongs")
    end

    test "only the owner sets them", %{book: book} do
      assert {:error, :unauthorized} = Formats.set_units(member(book, "editor"), book, "us")
      assert {:error, :not_found} = Formats.set_units(fake_scope([]), book, "us")
    end
  end

  describe "a PDF" do
    test "starts at the page usual for the book's units", %{scope: scope, book: book} do
      assert {:ok, format} = Formats.create(scope, book, "pdf", %{})
      settings = Formats.settings(format)
      assert settings["size"] == "a5"
      assert Formats.page_size(settings) == {148_000, 210_000}
      assert settings["facing"] and settings["margins"]

      {:ok, book} = Formats.set_units(scope, book, "us")
      assert {:ok, format} = Formats.create(scope, book, "pdf", %{})
      assert Formats.page_size(Formats.settings(format)) == {152_400, 228_600}
    end

    test "takes a named size, turned by its orientation", %{scope: scope, book: book} do
      params = %{"name" => " Hardback ", "size" => "legal", "orientation" => "landscape"}
      assert {:ok, format} = Formats.create(scope, book, "pdf", params)
      assert format.name == "Hardback"
      assert Formats.page_size(Formats.settings(format)) == {355_600, 215_900}
    end

    test "takes a custom size, margins and bleed in the book's units", ctx do
      %{scope: scope, book: book} = ctx
      {:ok, book} = Formats.set_units(scope, book, "us")

      params = %{
        "size" => "custom",
        "width" => "7",
        "height" => "10",
        "facing" => "false",
        "margins" => "true",
        "margin_inside" => "0.75",
        "margin_outside" => "0.5",
        "margin_top" => "0.5",
        "margin_bottom" => "0.75",
        "bleed_inside" => "0",
        "bleed_outside" => "0.125",
        "bleed_top" => "0.125",
        "bleed_bottom" => "0.125"
      }

      assert {:ok, format} = Formats.create(scope, book, "pdf", params)
      settings = Formats.settings(format)
      assert Formats.page_size(settings) == {177_800, 254_000}
      refute settings["facing"]
      assert settings["margin_inside"] == 19_050
      assert settings["bleed_outside"] == 3_175
      assert Formats.form("pdf", settings, "us")["bleed_outside"] == "0.125"
    end

    test "a field the form did not send keeps what the format had", ctx do
      %{scope: scope, book: book} = ctx
      {:ok, format} = Formats.create(scope, book, "pdf", %{"margin_top" => "30"})

      assert {:ok, format} =
               Formats.update(scope, book, format.uuid, %{"margins" => "false", "size" => "a4"})

      settings = Formats.settings(format)
      refute settings["margins"]
      assert settings["margin_top"] == 30_000
      assert settings["size"] == "a4"
    end

    test "names the fields it refuses", %{scope: scope, book: book} do
      bad = %{
        "size" => "a0",
        "orientation" => "sideways",
        "facing" => "maybe",
        "margin_top" => "abc",
        "bleed_top" => "999",
        "name" => String.duplicate("a", 81)
      }

      assert {:error, {:format_fields, fields}} = Formats.create(scope, book, "pdf", bad)
      assert Enum.sort(fields) == ~w(bleed_top facing margin_top name orientation size)

      assert {:error, {:format_fields, fields}} =
               Formats.create(scope, book, "pdf", %{"size" => "custom", "width" => "1"})

      assert "width" in fields
      assert Formats.list(book) == []
    end

    test "refuses margins that leave no room for text", %{scope: scope, book: book} do
      params = %{"size" => "a6", "margin_inside" => "60", "margin_outside" => "50"}
      assert {:error, {:format_fields, fields}} = Formats.create(scope, book, "pdf", params)
      assert Enum.sort(fields) == ~w(margin_inside margin_outside)

      assert {:ok, _} = Formats.create(scope, book, "pdf", Map.put(params, "margins", "false"))
    end
  end

  describe "EPUB and the web edition" do
    test "have their own settings, and a book takes one of each", %{scope: scope, book: book} do
      assert {:ok, epub} =
               Formats.create(scope, book, "epub", %{"toc_depth" => "3", "embed_fonts" => "false"})

      assert %{"toc_depth" => "3", "embed_fonts" => false, "align" => "justify"} =
               Formats.settings(epub)

      assert {:ok, web} = Formats.create(scope, book, "web", %{"pages" => "single"})
      assert %{"pages" => "single", "interactive" => true} = Formats.settings(web)

      assert {:error, :format_exists} = Formats.create(scope, book, "epub", %{})
      assert {:error, :format_exists} = Formats.create(scope, book, "web", %{})
      assert {:ok, _} = Formats.create(scope, book, "pdf", %{})
      assert {:ok, _} = Formats.create(scope, book, "pdf", %{})
      assert Enum.map(Formats.list(book), & &1.kind) == ~w(epub web pdf pdf)
    end

    test "refuse a value that is not one of the choices", %{scope: scope, book: book} do
      assert {:error, {:format_fields, ["images"]}} =
               Formats.create(scope, book, "epub", %{"images" => "tiny"})

      assert {:error, {:format_fields, ["kind"]}} = Formats.create(scope, book, "docx", %{})
    end
  end

  describe "access" do
    test "only the owner adds, changes and removes", %{scope: scope, book: book} do
      {:ok, format} = Formats.create(scope, book, "pdf", %{})
      editor = member(book, "editor")

      assert {:error, :unauthorized} = Formats.create(editor, book, "epub", %{})
      assert {:error, :unauthorized} = Formats.update(editor, book, format.uuid, %{})
      assert {:error, :unauthorized} = Formats.delete(editor, book, format.uuid)
      assert {:error, :not_found} = Formats.delete(fake_scope([]), book, format.uuid)
      assert [_] = Formats.list(book)

      assert {:ok, _} = Formats.delete(scope, book, format.uuid)
      assert Formats.list(book) == []
    end

    test "a format of another book is not found", %{scope: scope, book: book} do
      {:ok, other} = Books.create_book(scope, %{"title" => "Another"})
      {:ok, format} = Formats.create(scope, other, "pdf", %{})

      assert {:error, :not_found} = Formats.update(scope, book, format.uuid, %{})
      assert {:error, :not_found} = Formats.delete(scope, book, format.uuid)
      assert {:error, :not_found} = Formats.delete(scope, book, "not-a-uuid")
    end
  end
end
