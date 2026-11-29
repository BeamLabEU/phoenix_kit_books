defmodule PhoenixKitBooks.BooksTest do
  use PhoenixKitBooks.DataCase, async: true

  alias PhoenixKitBooks.{Books, Chapters, LiveCase, Migrations}
  alias PhoenixKitBooks.Schemas.{Book, Member}

  defp scope_for(user, permissions \\ ["books"]) do
    LiveCase.fake_scope(user_uuid: user.uuid, permissions: permissions)
  end

  setup do
    author = LiveCase.user_fixture()
    other = LiveCase.user_fixture()
    admin = LiveCase.user_fixture()

    %{
      author: scope_for(author),
      other: scope_for(other),
      other_user: other,
      admin: scope_for(admin, ["books", "*"])
    }
  end

  describe "the migration" do
    test "installs the current version and reports it at runtime" do
      assert Migrations.migrated_version_runtime() == Migrations.current_version()
    end
  end

  describe "create_book/2" do
    test "creates the book and makes its creator the owner", %{author: author} do
      assert {:ok, %Book{role: "owner", chapter_count: 0} = book} =
               Books.create_book(author, %{"title" => "The First Press"})

      assert book.title == "The First Press"
      assert book.language == "en"
      assert book.created_by_uuid == Books.user_uuid(author)

      assert [%Member{role: "owner"} = member] = Repo.all(Member)
      assert member.book_uuid == book.uuid
      assert member.user_uuid == Books.user_uuid(author)
    end

    test "returns the changeset for invalid input and writes nothing", %{author: author} do
      assert {:error, %Ecto.Changeset{}} = Books.create_book(author, %{"title" => " "})
      assert Repo.all(Book) == []
      assert Repo.all(Member) == []
    end

    test "needs a signed-in user" do
      assert {:error, :unauthorized} = Books.create_book(nil, %{"title" => "T"})
    end

    test "two users may use the same title", %{author: author, other: other} do
      assert {:ok, _} = Books.create_book(author, %{"title" => "Memoir"})
      assert {:ok, _} = Books.create_book(other, %{"title" => "Memoir"})
    end
  end

  describe "privacy" do
    setup %{author: author} do
      {:ok, book} = Books.create_book(author, %{"title" => "Private"})
      %{book: book}
    end

    test "a book is listed only for its members", %{author: author, other: other, book: book} do
      assert [%Book{uuid: uuid, role: "owner"}] = Books.list_books(author)
      assert uuid == book.uuid
      assert Books.list_books(other) == []
      assert Books.list_books(nil) == []
    end

    test "another user cannot open it, and cannot tell it exists", %{other: other, book: book} do
      assert Books.fetch_book(other, book.uuid) == {:error, :not_found}
      assert Books.fetch_book(other, Ecto.UUID.generate()) == {:error, :not_found}
      assert Books.fetch_book(nil, book.uuid) == {:error, :not_found}
    end

    test "another user cannot change it", %{other: other, book: book} do
      assert Books.update_book(other, book, %{"title" => "Mine now"}) == {:error, :unauthorized}
      assert Books.trash_book(other, book) == {:error, :unauthorized}
      assert Chapters.create_chapter(other, book, %{"title" => "X"}) == {:error, :unauthorized}
      assert Repo.get!(Book, book.uuid).title == "Private"
    end

    test "a malformed UUID is not found, not a crash", %{author: author} do
      assert Books.fetch_book(author, "nope") == {:error, :not_found}
      assert Books.fetch_book(author, nil) == {:error, :not_found}
      assert Books.fetch_book(author, %{"$ne" => 1}) == {:error, :not_found}
    end

    test "an administrator can open and change any book", %{admin: admin, book: book} do
      assert Books.manager?(admin)
      assert {:ok, %Book{role: "owner"}} = Books.fetch_book(admin, book.uuid)

      assert {:ok, %Book{title: "Renamed"}} =
               Books.update_book(admin, book, %{"title" => "Renamed"})
    end

    test "an administrator's own list stays their own unless they ask for all", %{
      admin: admin,
      book: book
    } do
      assert Books.list_books(admin) == []
      assert [%Book{uuid: uuid, role: "owner"}] = Books.list_books(admin, show: :all)
      assert uuid == book.uuid
    end

    test "show: :all is ignored for a user who is not an administrator", %{other: other} do
      refute Books.manager?(other)
      assert Books.list_books(other, show: :all) == []
    end

    test "a member sees the book with their own role", %{
      other: other,
      other_user: user,
      book: book
    } do
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})

      assert {:ok, %Book{role: "viewer"}} = Books.fetch_book(other, book.uuid)
      assert [%Book{role: "viewer"}] = Books.list_books(other)
      assert Books.authorize(other, book, :read) == :ok
      assert Books.authorize(other, book, :write) == {:error, :unauthorized}
      assert Chapters.create_chapter(other, book, %{"title" => "X"}) == {:error, :unauthorized}
    end

    test "an editor writes chapters but does not manage the book", %{
      other: other,
      other_user: user,
      book: book
    } do
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "editor"})

      assert {:ok, _chapter} = Chapters.create_chapter(other, book, %{"title" => "One"})
      assert Books.update_book(other, book, %{"title" => "X"}) == {:error, :unauthorized}
    end
  end

  describe "can?/2" do
    test "roles are ordered viewer, editor, owner" do
      assert Books.can?("viewer", :read)
      refute Books.can?("viewer", :write)
      assert Books.can?("editor", :write)
      refute Books.can?("editor", :manage)
      assert Books.can?("owner", :manage)
      refute Books.can?(nil, :read)
      refute Books.can?("stranger", :read)
    end
  end

  describe "listing" do
    test "counts live chapters and puts the most recently changed book first", %{author: author} do
      {:ok, first} = Books.create_book(author, %{"title" => "First"})
      {:ok, second} = Books.create_book(author, %{"title" => "Second"})

      {:ok, _} = Chapters.create_chapter(author, first, %{"title" => "One"})
      {:ok, two} = Chapters.create_chapter(author, first, %{"title" => "Two"})
      {:ok, _} = Chapters.trash_chapter(author, first, two)

      assert [%Book{uuid: a, chapter_count: 1}, %Book{uuid: b, chapter_count: 0}] =
               Books.list_books(author)

      assert {a, b} == {first.uuid, second.uuid}
    end
  end

  describe "trash" do
    test "a trashed book leaves the list and comes back on restore", %{author: author} do
      {:ok, book} = Books.create_book(author, %{"title" => "T"})
      assert {:ok, %Book{trashed_at: %DateTime{}} = trashed} = Books.trash_book(author, book)

      assert Books.list_books(author) == []
      assert [%Book{}] = Books.list_books(author, trashed: true)
      assert Books.fetch_book(author, book.uuid) == {:error, :not_found}
      assert {:ok, _} = Books.fetch_book(author, book.uuid, include_trashed: true)

      assert {:ok, %Book{trashed_at: nil}} = Books.restore_book(author, trashed)
      assert [%Book{}] = Books.list_books(author)
    end
  end
end
