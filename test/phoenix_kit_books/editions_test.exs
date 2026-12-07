defmodule PhoenixKitBooks.EditionsTest do
  use PhoenixKitBooks.DataCase

  import PhoenixKitBooks.LiveCase, only: [fake_scope: 1, user_fixture: 0]

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.{Bucket, File, Folder}
  alias PhoenixKitBooks.{Books, Chapters, Editions, Formats, Galleries}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses: a / history"})
    {:ok, format} = Formats.create(scope, book, "pdf", %{})
    {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => "One"})
    {:ok, _} = Chapters.save_chapter(scope, book, chapter, "Text.\n")
    %{scope: scope, book: book, format: format}
  end

  defp bucket(_ctx) do
    root =
      Path.join(System.tmp_dir!(), "books-editions-test-#{System.unique_integer([:positive])}")

    Elixir.File.mkdir_p!(root)
    # Core's migration seeds a local bucket at priv/media of the working
    # directory, and a library's profile stores into it: it is pointed at the
    # test's own directory, so no file lands in this repository.
    Repo.update_all(Bucket, set: [endpoint: root])
    Repo.insert!(%Bucket{name: "Test", provider: "local", endpoint: root, enabled: true})
    # Core remembers the enabled buckets for a while.
    :persistent_term.erase(:phoenix_kit_buckets_cache)

    on_exit(fn ->
      :persistent_term.erase(:phoenix_kit_buckets_cache)
      Elixir.File.rm_rf!(root)
    end)

    %{root: root}
  end

  describe "generate/3" do
    # The test app runs no Oban: core says it could not queue the PDF's thumbnail.
    @describetag :capture_log
    setup :bucket

    test "keeps the PDF as a file of the book's library, in its folder", ctx do
      %{scope: scope, book: book, format: format} = ctx

      assert {:ok, edition} = Editions.generate(scope, book, format)
      assert edition.format_uuid == format.uuid
      assert edition.format_name == "PDF A5"
      assert edition.pages == 1
      assert edition.name =~ ~r/^Presses a history - PDF A5 - \d{4}-\d\d-\d\d \d\d\.\d\d\.pdf$/
      assert edition.url =~ edition.file_uuid
      assert edition.url == edition.open_url <> "?dl=1"

      {:ok, library} = Galleries.library(scope, book)
      file = Repo.get!(File, edition.file_uuid)
      assert file.library_uuid == library.uuid
      assert file.mime_type == "application/pdf"
      assert file.size == edition.size

      folder = Repo.get!(Folder, file.folder_uuid)

      assert {folder.name, folder.library_uuid, folder.parent_uuid} ==
               {Editions.folder_name(), library.uuid, nil}

      assert {:ok, path, _file} = Storage.retrieve_file(file.uuid)
      assert "%PDF" <> _ = Elixir.File.read!(path)
    end

    test "every generation is a file of its own, in the one folder", ctx do
      %{scope: scope, book: book, format: format} = ctx

      {:ok, first} = Editions.generate(scope, book, format)
      {:ok, second} = Editions.generate(scope, book, format)
      refute first.file_uuid == second.file_uuid

      assert [newest, oldest] = Editions.list(scope, book)
      assert {newest.file_uuid, oldest.file_uuid} == {second.file_uuid, first.file_uuid}

      folders = Repo.all(from(f in Folder, where: f.name == ^Editions.folder_name()))
      assert length(folders) == 1
    end

    test "an editor may generate; a viewer and a stranger may not", ctx do
      %{scope: scope, book: book, format: format} = ctx

      member = fn role ->
        user = user_fixture()
        Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: role})
        fake_scope(user_uuid: user.uuid, email: user.email)
      end

      assert {:ok, _} = Editions.generate(member.("editor"), book, format)
      viewer = member.("viewer")
      assert Editions.generate(viewer, book, format) == {:error, :unauthorized}
      # The viewer still sees what was generated.
      assert [_] = Editions.list(viewer, book)

      stranger = user_fixture()
      stranger = fake_scope(user_uuid: stranger.uuid, email: stranger.email)
      assert Editions.generate(stranger, book, format) == {:error, :not_found}
      assert Editions.list(stranger, book) == []
      assert [_] = Editions.list(scope, book)
    end

    test "a file trashed in Media is gone from the list; an image never is in it", ctx do
      %{scope: scope, book: book, format: format} = ctx
      {:ok, edition} = Editions.generate(scope, book, format)
      {:ok, library} = Galleries.library(scope, book)

      Repo.insert!(%File{
        library_uuid: library.uuid,
        original_file_name: "plate.png",
        file_name: "plate.png",
        mime_type: "image/png",
        file_type: "image",
        ext: "png",
        file_checksum: String.duplicate("a", 64),
        user_file_checksum: Ecto.UUID.generate(),
        size: 70,
        user_uuid: Books.user_uuid(scope),
        status: "active"
      })

      assert [_] = Editions.list(scope, book)
      {:ok, _} = Storage.trash_file(edition.file_uuid)
      assert Editions.list(scope, book) == []
    end

    test "only a PDF format, and only one of this book", ctx do
      %{scope: scope, book: book} = ctx
      {:ok, epub} = Formats.create(scope, book, "epub", %{})
      assert Editions.generate(scope, book, epub) == {:error, :not_generated}

      {:ok, other} = Books.create_book(scope, %{"title" => "Other"})
      {:ok, foreign} = Formats.create(scope, other, "pdf", %{})
      assert Editions.generate(scope, book, foreign) == {:error, :not_found}
      assert Editions.list(scope, book) == []
    end
  end

  test "a book with no library has no generated files", ctx do
    assert Editions.list(ctx.scope, ctx.book) == []
  end
end
