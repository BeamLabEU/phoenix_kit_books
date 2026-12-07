defmodule PhoenixKitBooks.PagesTest do
  use PhoenixKitBooks.DataCase

  import PhoenixKitBooks.LiveCase, only: [fake_scope: 1, user_fixture: 0]

  alias PhoenixKitBooks.{Blocks, Books, Chapters, Formats, Pages}

  setup do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    {:ok, format} = Formats.create(scope, book, "pdf", %{})
    %{scope: scope, book: book, format: format}
  end

  defp chapter(scope, book, title, markdown) do
    {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => title})
    {:ok, chapter} = Chapters.save_chapter(scope, book, chapter, markdown)
    chapter
  end

  defp long(words), do: String.duplicate("Type was cast in lead and set by hand. ", words)

  test "a book typesets into pages of the format's size", %{scope: scope, book: book} = ctx do
    chapter(scope, book, "One", "First paragraph.\n\nSecond paragraph.\n")

    assert {:ok, %Pages{} = pages} = Pages.typeset(book, ctx.format)
    assert pages.count == 1
    assert pages.facing
    # A5 in points.
    assert_in_delta pages.width, 419.53, 0.01
    assert_in_delta pages.height, 595.28, 0.01
  end

  test "a page answers its image without links and the place of every block on it", ctx do
    %{scope: scope, book: book} = ctx
    chapter = chapter(scope, book, "One", "First paragraph.\n\nSecond paragraph.\n")
    {:ok, stored} = Chapters.fetch_chapter(book, chapter.uuid)
    [first, second] = for %{id: id} <- Blocks.parse(stored.content), do: id

    {:ok, pages} = Pages.typeset(book, ctx.format)
    assert {:ok, %{number: 1, svg: svg, marks: marks}} = Pages.page(pages, 1)

    assert svg =~ ~r/\A<svg viewBox="0 0 [\d.]+ [\d.]+" xmlns/
    refute svg =~ "<a "
    refute svg =~ "pkb-block"
    # Every ID in the image, and every reference to one, carries the page.
    assert svg =~ ~s| id="p1-|
    refute svg =~ ~r/\sid="(?!p1-)/
    refute svg =~ ~r/href="#(?!p1-)/

    # The opening, then the blocks, from the top of the page down.
    assert Enum.map(marks, & &1.id) == [chapter.uuid, first, second]
    assert Enum.all?(marks, &(&1.item == chapter.uuid))

    for mark <- marks do
      assert mark.x >= 0 and mark.y >= 0 and mark.width > 0 and mark.height > 0
      assert mark.x + mark.width <= pages.width
      assert mark.y + mark.height <= pages.height
    end

    [opening, a, b] = marks
    assert opening.y + opening.height <= a.y + 0.01
    assert a.y + a.height <= b.y + 0.01
  end

  test "a block that runs over a page break is marked on both pages", ctx do
    %{scope: scope, book: book} = ctx
    chapter = chapter(scope, book, "One", long(400) <> "\n")
    {:ok, stored} = Chapters.fetch_chapter(book, chapter.uuid)
    [%{id: id}] = Blocks.parse(stored.content)

    {:ok, pages} = Pages.typeset(book, ctx.format)
    assert pages.count >= 2

    for number <- [1, 2] do
      {:ok, page} = Pages.page(pages, number)
      assert id in Enum.map(page.marks, & &1.id)
    end
  end

  test "only committed text is typeset, and a trashed chapter is not", ctx do
    %{scope: scope, book: book} = ctx
    kept = chapter(scope, book, "Kept", "Kept text.\n")
    gone = chapter(scope, book, "Gone", "Gone text.\n")
    {:ok, _} = Chapters.trash_chapter(scope, book, gone)

    {:ok, pages} = Pages.typeset(book, ctx.format)
    assert pages.count == 1
    assert Pages.target(pages, kept.uuid) == kept.uuid
    assert Pages.target(pages, gone.uuid) == nil
  end

  test "page/2 refuses a page the book does not have", %{book: book, format: format} do
    {:ok, pages} = Pages.typeset(book, format)
    assert pages.count == 1
    assert Pages.page(pages, 0) == :error
    assert Pages.page(pages, 2) == :error
    assert Pages.page(pages, "1") == :error
  end

  test "target/2 answers nothing for an ID the document did not mark", ctx do
    {:ok, pages} = Pages.typeset(ctx.book, ctx.format)
    assert Pages.target(pages, Ecto.UUID.generate()) == nil
    assert Pages.target(pages, nil) == nil
  end

  describe "spread/2" do
    defp pages(count, facing) do
      %Pages{width: 1.0, height: 1.0, facing: facing, count: count, images: {}, targets: %{}}
    end

    test "facing pages: the first alone, then even with the next odd" do
      book = pages(6, true)
      assert Pages.spread(book, 1) == [1]
      assert Pages.spread(book, 2) == [2, 3]
      assert Pages.spread(book, 3) == [2, 3]
      assert Pages.spread(book, 6) == [6]
      assert Pages.spread(pages(5, true), 5) == [4, 5]
    end

    test "single pages, and numbers outside the book" do
      assert Pages.spread(pages(3, false), 2) == [2]
      assert Pages.spread(pages(3, true), 99) == [2, 3]
      assert Pages.spread(pages(3, true), -4) == [1]
      assert Pages.spread(pages(0, true), 1) == []
    end
  end

  describe "images" do
    alias PhoenixKit.Modules.Storage.{Bucket, File, FileInstance}
    alias PhoenixKitBooks.Galleries
    alias PhoenixKitBooks.Test.Repo

    # A 1 × 1 PNG.
    @png Base.decode64!(
           "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
         )

    setup do
      root =
        Path.join(System.tmp_dir!(), "books-pages-test-#{System.unique_integer([:positive])}")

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

    # One image of the book's library with the variants given, each
    # `{variant, ext, bytes}`, stored in the test bucket.
    defp image(ctx, book, variants) do
      {:ok, library} = Galleries.library(ctx.scope, book, create: true)

      file =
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
          user_uuid: Books.user_uuid(ctx.scope),
          status: "active"
        })

      for {variant, ext, bytes} <- variants do
        path = "#{file.uuid}/#{variant}.#{ext}"
        Elixir.File.mkdir_p!(Path.join(ctx.root, file.uuid))
        Elixir.File.write!(Path.join(ctx.root, path), bytes)

        Repo.insert!(%FileInstance{
          file_uuid: file.uuid,
          variant_name: variant,
          file_name: path,
          mime_type: "image/#{ext}",
          ext: ext,
          checksum: String.duplicate("b", 64),
          size: byte_size(bytes),
          processing_status: "completed"
        })
      end

      file
    end

    test "read_images/3 takes the most wanted variant Typst reads, of this book only", ctx do
      %{scope: scope, book: book} = ctx
      mine = image(ctx, book, [{"original", "png", @png <> "x"}, {"medium", "png", @png}])
      heic = image(ctx, book, [{"original", "heic", "not for typst"}])
      {:ok, other} = Books.create_book(scope, %{"title" => "Another"})
      foreign = image(ctx, other, [{"original", "png", @png}])

      ids = [mine.uuid, heic.uuid, foreign.uuid, "not a uuid", nil]

      assert Galleries.read_images(book, ids, ~w(medium original)) ==
               %{mine.uuid => %{name: mine.uuid <> ".png", data: @png}}

      assert %{data: original} = Galleries.read_images(book, ids, ~w(original medium))[mine.uuid]
      assert original == @png <> "x"

      assert Galleries.read_images(book, ids, ~w(large)) == %{}
      assert Galleries.read_images(book, [], ~w(original)) == %{}
    end

    test "a file storage cannot hand over is left out", ctx do
      file = image(ctx, ctx.book, [{"medium", "png", @png}])
      Elixir.File.rm_rf!(Path.join(ctx.root, file.uuid))

      assert Galleries.read_images(ctx.book, [file.uuid], ~w(medium)) == %{}
    end

    test "a figure's image is in the page; one that is gone is a box", ctx do
      %{scope: scope, book: book, format: format} = ctx
      file = image(ctx, book, [{"medium", "png", @png}])
      chapter(scope, book, "One", ~s|<Figure file="#{file.uuid}">Seen</Figure>\n|)

      {:ok, pages} = Pages.typeset(book, format)
      {:ok, %{svg: with_image}} = Pages.page(pages, 1)
      assert with_image =~ "<image"

      Elixir.File.rm_rf!(Path.join(ctx.root, file.uuid))
      {:ok, pages} = Pages.typeset(book, format)
      {:ok, %{svg: without}} = Pages.page(pages, 1)
      refute without =~ "<image"
    end

    test "an image Typst cannot read costs the images, not the pages", ctx do
      %{scope: scope, book: book, format: format} = ctx
      file = image(ctx, book, [{"medium", "png", "these bytes are no image"}])
      chapter(scope, book, "One", ~s|<Figure file="#{file.uuid}">Seen</Figure>\n\nText.\n|)

      assert {:ok, pages} = Pages.typeset(book, format)
      {:ok, %{svg: svg, marks: marks}} = Pages.page(pages, 1)
      refute svg =~ "<image"
      assert length(marks) == 3
      assert {:ok, "%PDF" <> _} = Pages.pdf(book, format)
    end
  end

  test "pdf/2 is the book as a PDF file", %{scope: scope, book: book, format: format} do
    chapter(scope, book, "One", "Text.\n")
    assert {:ok, "%PDF" <> _} = Pages.pdf(book, format)
  end
end
