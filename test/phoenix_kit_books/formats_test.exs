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
      refute settings["print"]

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
        "bleed_bottom" => "0.125",
        "print" => "true"
      }

      assert {:ok, format} = Formats.create(scope, book, "pdf", params)
      settings = Formats.settings(format)
      assert Formats.page_size(settings) == {177_800, 254_000}
      refute settings["facing"]
      assert settings["print"]
      assert settings["margin_inside"] == 19_050
      assert settings["bleed_outside"] == 3_175
      assert Formats.form("pdf", settings, "us")["bleed_outside"] == "0.125"
    end

    test "a field the form did not send keeps what the format had", ctx do
      %{scope: scope, book: book} = ctx

      {:ok, format} =
        Formats.create(scope, book, "pdf", %{"name" => "Print edition", "margin_top" => "30"})

      assert {:ok, format} =
               Formats.update(scope, book, format.uuid, %{"margins" => "false", "size" => "a4"})

      assert format.name == "Print edition"
      settings = Formats.settings(format)
      refute settings["margins"]
      assert settings["margin_top"] == 30_000
      assert settings["size"] == "a4"

      assert {:ok, cleared} = Formats.update(scope, book, format.uuid, %{"name" => ""})
      assert cleared.name == ""
    end

    test "refuses a NUL byte in the format name", %{scope: scope, book: book} do
      assert {:error, {:format_fields, ["name"]}} =
               Formats.create(scope, book, "pdf", %{"name" => "bad\0name"})
    end

    test "format changes advance the book's updated_at", %{scope: scope, book: book} do
      past = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.truncate(:microsecond)
      book |> Ecto.Changeset.change(updated_at: past) |> Repo.update!()

      assert {:ok, format} = Formats.create(scope, book, "pdf", %{})

      assert DateTime.compare(Repo.get!(PhoenixKitBooks.Schemas.Book, book.uuid).updated_at, past) ==
               :gt

      book |> Ecto.Changeset.change(updated_at: past) |> Repo.update!()
      assert {:ok, _} = Formats.update(scope, book, format.uuid, %{"size" => "a4"})

      assert DateTime.compare(Repo.get!(PhoenixKitBooks.Schemas.Book, book.uuid).updated_at, past) ==
               :gt

      book |> Ecto.Changeset.change(updated_at: past) |> Repo.update!()
      assert {:ok, _} = Formats.delete(scope, book, format.uuid)

      assert DateTime.compare(Repo.get!(PhoenixKitBooks.Schemas.Book, book.uuid).updated_at, past) ==
               :gt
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

    test "a custom page keeps the sides that were typed", %{scope: scope, book: book} do
      params = %{
        "size" => "custom",
        "orientation" => "portrait",
        "width" => "200",
        "height" => "130",
        "margins" => "true",
        "margin_inside" => "80",
        "margin_outside" => "60",
        "margin_top" => "10",
        "margin_bottom" => "10"
      }

      assert {:ok, format} = Formats.create(scope, book, "pdf", params)
      assert Formats.page_size(Formats.settings(format)) == {200_000, 130_000}
    end

    test "choosing a named size stores that size's portrait sides", ctx do
      %{scope: scope, book: book} = ctx

      {:ok, format} =
        Formats.create(scope, book, "pdf", %{
          "size" => "custom",
          "width" => "200",
          "height" => "130"
        })

      assert {:ok, format} = Formats.update(scope, book, format.uuid, %{"size" => "letter"})
      settings = Formats.settings(format)
      assert settings["width"] == 215_900
      assert settings["height"] == 279_400
      assert Formats.page_size(settings) == {215_900, 279_400}
    end

    test "units and properties share one map without dropping each other's keys", ctx do
      %{scope: scope, book: book} = ctx

      stored =
        book
        |> Ecto.Changeset.change(settings: %{"translation_languages" => ["et"], "other" => 1})
        |> Repo.update!()

      assert {:ok, with_units} = Formats.set_units(scope, book, "us")
      assert with_units.settings["units"] == "us"
      assert with_units.settings["translation_languages"] == ["et"]
      assert with_units.settings["other"] == 1

      assert {:ok, updated} = Books.update_book(scope, stored, %{translation_languages: ["ru"]})
      assert updated.settings["units"] == "us"
      assert updated.settings["translation_languages"] == ["ru"]
      assert updated.settings["other"] == 1
      assert updated.role == stored.role

      {:ok, _} = Books.trash_book(scope, book)
      assert {:error, :not_found} = Books.update_book(scope, book, %{title: "After trash"})
      assert {:error, :not_found} = Formats.set_units(scope, book, "metric")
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
