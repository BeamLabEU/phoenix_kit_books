defmodule PhoenixKitBooks.SchemasTest do
  use ExUnit.Case, async: true

  alias PhoenixKitBooks.Migrations
  alias PhoenixKitBooks.Schemas.{Book, Chapter, Member}

  describe "Book.changeset/2" do
    test "needs a title and trims it" do
      refute Book.changeset(%Book{}, %{}).valid?
      refute Book.changeset(%Book{}, %{title: "   "}).valid?

      changeset = Book.changeset(%Book{}, %{title: "  The First Press  "})
      assert changeset.valid?
      assert Ecto.Changeset.get_field(changeset, :title) == "The First Press"
      assert Ecto.Changeset.get_field(changeset, :language) == "en"
    end

    test "accepts language codes and rejects anything else" do
      for code <- ~w(en et ru pt-BR zh-Hant) do
        assert Book.changeset(%Book{}, %{title: "T", language: code}).valid?, code
      end

      for code <- ["English", "e", "en_US", "en us"] do
        refute Book.changeset(%Book{}, %{title: "T", language: code}).valid?, code
      end
    end

    test "never casts ownership, the trash flag or settings" do
      changeset =
        Book.changeset(%Book{}, %{
          title: "T",
          created_by_uuid: Ecto.UUID.generate(),
          trashed_at: DateTime.utc_now(),
          settings: %{"x" => 1}
        })

      assert Map.keys(changeset.changes) == [:title]
    end

    test "translation targets exclude the primary language and preserve other settings" do
      book = %Book{
        title: "T",
        settings: %{"other" => true, "translation_languages" => ["et", "ru"]}
      }

      changeset = Book.changeset(book, %{language: "et"})
      assert changeset.valid?
      assert changeset.changes.settings == %{"other" => true, "translation_languages" => ["ru"]}
      refute Book.changeset(book, %{translation_languages: ["made-up"]}).valid?
    end

    test "limits the title length" do
      refute Book.changeset(%Book{}, %{title: String.duplicate("a", 301)}).valid?
    end
  end

  describe "Chapter.changeset/2" do
    test "casts the title only" do
      changeset =
        Chapter.changeset(%Chapter{}, %{title: " One ", content: "x", revision: 9, position: 4})

      assert changeset.valid?
      assert changeset.changes == %{title: "One"}
    end

    test "needs a title" do
      refute Chapter.changeset(%Chapter{}, %{title: ""}).valid?
    end
  end

  describe "Member.changeset/2" do
    test "accepts the known roles only" do
      user_uuid = Ecto.UUID.generate()

      for role <- Member.roles() do
        assert Member.changeset(%Member{}, %{user_uuid: user_uuid, role: role}).valid?
      end

      refute Member.changeset(%Member{}, %{user_uuid: user_uuid, role: "admin"}).valid?
      refute Member.changeset(%Member{}, %{role: "owner"}).valid?
    end
  end

  describe "Migrations" do
    test "current_version/0 is a positive integer" do
      assert Migrations.current_version() >= 1
    end

    test "parse_version_comment/1 reads only a bare version number" do
      assert Migrations.parse_version_comment("1") == {:ok, 1}
      assert Migrations.parse_version_comment(" 12 ") == {:ok, 12}
      assert Migrations.parse_version_comment("books v1") == :unstamped
      assert Migrations.parse_version_comment("-1") == :unstamped
      assert Migrations.parse_version_comment(nil) == :unstamped
    end

    test "the module returns the coordinator" do
      assert PhoenixKitBooks.migration_module() == Migrations
    end
  end
end
