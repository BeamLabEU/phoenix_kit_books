defmodule PhoenixKitBooks.CoversTest do
  use PhoenixKitBooks.DataCase

  import PhoenixKitBooks.LiveCase, only: [fake_scope: 1, user_fixture: 0]

  alias PhoenixKit.Modules.Storage.{Bucket, File, FileInstance}
  alias PhoenixKitBooks.{Books, Chapters, Covers, Editions, Formats, Galleries, Typesetter}
  alias PhoenixKitBooks.Schemas.{Book, Member}
  alias PhoenixKitBooks.Test.Repo
  alias PhoenixKitBooks.Typst

  # A 1 × 1 PNG.
  @png Base.decode64!(
         "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
       )

  # US Trade, 6 × 9 in.
  defp trade(more \\ %{}), do: "pdf" |> Formats.defaults("us") |> Map.merge(more)

  describe "geometry/2" do
    test "the page is the bleed, the back, the spine, the front and the bleed" do
      # KDP's own sum for 6 × 9 in, 270 pages on white paper: a spine of
      # 0.608 in and a cover of 12.858 × 9.25 in.
      geometry = Covers.geometry(trade(), 270)
      assert geometry.trim == {152_400, 228_600}
      assert_in_delta geometry.spine, 0.608 * 25_400, 10
      assert_in_delta geometry.width, 12.858 * 25_400, 10
      assert geometry.height == 234_950
      assert geometry.spine_text

      # The barcode's place is at the foot of the back, beside the spine.
      assert geometry.barcode.x + geometry.barcode.width == 3_175 + 152_400 - 6_350
      assert geometry.barcode.y + geometry.barcode.height == 3_175 + 228_600 - 6_350
    end

    test "the spine follows the paper and the pages, counted up to an even number" do
      assert Covers.geometry(trade(%{"paper" => "cream"}), 200).spine == 12_700
      assert Covers.geometry(trade(%{"paper" => "color_premium"}), 200).spine == 11_923
      assert Covers.geometry(trade(), 199) == Covers.geometry(trade(), 200)
      assert Covers.geometry(trade(), 0).spine == 0

      refute Covers.geometry(trade(), 78).spine_text
      assert Covers.geometry(trade(), 79).spine_text
    end

    test "one image says which spine it was drawn for" do
      geometry = Covers.geometry(trade(), 270)
      # At 300 pixels to the inch, exactly this cover.
      exact = {round(geometry.width / 25_400 * 300), round(geometry.height / 25_400 * 300)}
      assert_in_delta Covers.drawn_spine(geometry, exact), geometry.spine, 100

      thin = Covers.geometry(trade(), 100)
      assert Covers.drawn_spine(thin, exact) - thin.spine > 9_000
    end
  end

  describe "the cover's settings" do
    test "read/1 gives every option, the stored ones that hold over the defaults" do
      assert %{"mode" => "two", "front" => nil, "color" => "#ffffff", "spine_text" => true} =
               Covers.read(%Book{})

      uuid = Ecto.UUID.generate()

      stored = %{
        "mode" => "one",
        "wrap" => uuid,
        "front" => "not a uuid",
        "color" => "red); #panic(",
        "ink" => "neon",
        "x" => 1
      }

      cover = Covers.read(%Book{settings: %{"cover" => stored}})
      assert cover["mode"] == "one" and cover["wrap"] == uuid
      assert cover["front"] == nil and cover["color"] == "#ffffff" and cover["ink"] == "dark"
      refute Map.has_key?(cover, "x")

      assert Covers.files(cover) == [uuid]
      assert Covers.artwork?(cover)
      refute Covers.artwork?(Map.put(cover, "mode", "two"))
    end
  end

  describe "with a book" do
    setup do
      user = user_fixture()
      scope = fake_scope(user_uuid: user.uuid, email: user.email)
      {:ok, book} = Books.create_book(scope, %{"title" => "Presses #1"})
      {:ok, format} = Formats.create(scope, book, "pdf", %{"printer" => "kdp"})
      {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => "One"})
      {:ok, _} = Chapters.save_chapter(scope, book, chapter, "Text.\n")

      root =
        Path.join(System.tmp_dir!(), "books-covers-test-#{System.unique_integer([:positive])}")

      Elixir.File.mkdir_p!(root)
      Repo.update_all(Bucket, set: [endpoint: root])
      Repo.insert!(%Bucket{name: "Test", provider: "local", endpoint: root, enabled: true})
      :persistent_term.erase(:phoenix_kit_buckets_cache)

      on_exit(fn ->
        :persistent_term.erase(:phoenix_kit_buckets_cache)
        Elixir.File.rm_rf!(root)
      end)

      %{scope: scope, book: book, format: format, root: root}
    end

    # An image of the book's library, of the pixels given.
    defp image(ctx, book, {width, height}) do
      {:ok, library} = Galleries.library(ctx.scope, book, create: true)

      file =
        Repo.insert!(%File{
          library_uuid: library.uuid,
          original_file_name: "art.png",
          file_name: "art.png",
          mime_type: "image/png",
          file_type: "image",
          ext: "png",
          file_checksum: String.duplicate("a", 64),
          user_file_checksum: Ecto.UUID.generate(),
          size: 70,
          width: width,
          height: height,
          user_uuid: Books.user_uuid(ctx.scope),
          status: "active"
        })

      path = "#{file.uuid}/original.png"
      Elixir.File.mkdir_p!(Path.join(ctx.root, file.uuid))
      Elixir.File.write!(Path.join(ctx.root, path), @png)

      Repo.insert!(%FileInstance{
        file_uuid: file.uuid,
        variant_name: "original",
        file_name: path,
        mime_type: "image/png",
        ext: "png",
        checksum: String.duplicate("b", 64),
        size: byte_size(@png),
        processing_status: "completed"
      })

      file
    end

    test "front/2 is the picture that stands for the book: the front, or the one image", ctx do
      %{scope: scope, book: book} = ctx
      assert Covers.front(scope, book) == nil

      front = image(ctx, book, {1600, 2560})
      wrap = image(ctx, book, {3300, 2560})
      {:ok, book} = Covers.set_image(scope, book, "front", front.uuid)
      {:ok, book} = Covers.set_image(scope, book, "wrap", wrap.uuid)

      assert %{side: :whole, url: url} = Covers.front(scope, book)
      assert url =~ front.uuid

      {:ok, one} = Covers.change(scope, book, %{"mode" => "one"})
      assert %{side: :right, url: url} = Covers.front(scope, one)
      assert url =~ wrap.uuid

      # Nobody who may not open the book, and no image that left the library.
      assert Covers.front(fake_scope(user: user_fixture()), book) == nil
      Repo.update_all(File, set: [trashed_at: DateTime.utc_now()])
      assert Covers.front(scope, book) == nil
    end

    test "change/3 takes the form's options and refuses what does not hold", ctx do
      %{scope: scope, book: book} = ctx

      assert {:ok, book} =
               Covers.change(scope, book, %{
                 "mode" => "one",
                 "color" => "#22333B",
                 "ink" => "light",
                 "spine_text" => "false",
                 "front" => Ecto.UUID.generate()
               })

      assert %{"mode" => "one", "color" => "#22333b", "ink" => "light", "spine_text" => false} =
               Covers.read(book)

      # An image is not put in through the form.
      assert Covers.read(book)["front"] == nil

      assert Covers.change(scope, book, %{"color" => "red", "mode" => "three"}) ==
               {:error, {:cover_fields, ["color", "mode"]}}

      viewer = user_fixture()
      Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: viewer.uuid, role: "viewer"})

      assert Covers.change(fake_scope(user: viewer), book, %{"mode" => "two"}) ==
               {:error, :unauthorized}
    end

    test "set_image/4 takes an image of the book's own library", ctx do
      %{scope: scope, book: book} = ctx
      art = image(ctx, book, {1800, 2700})
      {:ok, other} = Books.create_book(scope, %{"title" => "Another"})
      foreign = image(ctx, other, {10, 10})

      assert {:ok, book} = Covers.set_image(scope, book, "front", art.uuid)
      assert Covers.read(book)["front"] == art.uuid
      assert Covers.artwork?(Covers.read(book))

      assert Covers.set_image(scope, book, "back", foreign.uuid) ==
               {:error, {:cover_fields, ["file"]}}

      assert Covers.set_image(scope, book, "spine", art.uuid) ==
               {:error, {:cover_fields, ["slot"]}}

      # The media browser is told the cover holds the file.
      guard = PhoenixKitBooks.Galleries.RemovalGuard
      assert [place] = guard.places([art.uuid, foreign.uuid], %{scope: scope})
      assert place.file_uuid == art.uuid and place.label == "Cover"
      assert place.href == PhoenixKitBooks.Paths.cover(book.uuid)

      assert {:ok, book} = Covers.set_image(scope, book, "front", nil)
      refute Covers.artwork?(Covers.read(book))
      assert guard.places([art.uuid], %{scope: scope}) == []
    end

    test "the cover typesets in both ways, with guides and for a printer", ctx do
      %{scope: scope, book: book, format: format} = ctx
      art = image(ctx, book, {1800, 2700})

      # Nothing chosen yet: grey panels under the guides.
      assert {:ok, "<svg" <> _ = svg} = Covers.preview(book, format, 200, labels: %{barcode: "B"})
      assert svg =~ "#e6007e"

      {:ok, book} = Covers.set_image(scope, book, "front", art.uuid)
      {:ok, book} = Covers.set_image(scope, book, "back", art.uuid)
      {:ok, book} = Covers.set_image(scope, book, "wrap", art.uuid)
      {:ok, book} = Covers.change(scope, book, %{"color" => "#22333b", "ink" => "light"})

      for mode <- Covers.modes() do
        {:ok, book} = Covers.change(scope, book, %{"mode" => mode})
        assert {:ok, "<svg" <> _} = Covers.preview(book, format, 200)
        assert {:ok, "%PDF" <> _ = pdf} = Covers.pdf(book, format, 200)
        # One page, and no guide on it.
        assert length(Regex.scan(~r{/Type\s*/Page(?![s\w])}, pdf)) == 1
      end

      assert {:ok, "%PDF" <> _} = Covers.pdf(book, format, 200, template: true)

      # A4 cover panel is 151.175 mm wide: 1800 px across it is 302 to the inch.
      {:ok, book} = Covers.change(scope, book, %{"mode" => "two"})
      geometry = Covers.geometry(Formats.settings(format), 200)

      assert %{"front" => 302, "back" => 302} =
               Covers.resolutions(book, Covers.read(book), geometry)
    end

    test "a cover for a printer has nothing transparent, whatever the title", ctx do
      %{scope: scope, book: book, format: format} = ctx
      {:ok, book} = Covers.change(scope, book, %{"color" => "#22333b"})
      geometry = Covers.geometry(Formats.settings(format), 200)
      hostile = %{book | title: "#panic(\"x\") ] ) *_ <%= 1 %>"}
      source = Typst.Cover.source(hostile, geometry, Covers.read(book), guides: true)
      assert {:ok, [_one]} = Typesetter.svg(source)

      dated = "#set document(date: datetime(year: 2026, month: 1, day: 1))\n"
      plain = Typst.Cover.source(book, geometry, Covers.read(book))
      assert {:ok, "%PDF" <> _} = Typesetter.Nif.pdf(dated <> plain, %{}, ["a-1b"])
    end

    @tag :capture_log
    test "a cover is generated and kept as a part of the format's files", ctx do
      %{scope: scope, book: book, format: format} = ctx
      assert Editions.generate_cover(scope, book, format) == {:error, :cover_missing}

      assert {:ok, %{part: "template", pages: 1}} =
               Editions.generate_cover(scope, book, format, template: true)

      art = image(ctx, book, {1800, 2700})
      {:ok, book} = Covers.set_image(scope, book, "front", art.uuid)
      assert {:ok, %{part: "cover", name: name}} = Editions.generate_cover(scope, book, format)
      assert name =~ "Presses #1 - PDF A5 - cover - "

      assert [%{part: "cover"}, %{part: "template"}] = Editions.list(scope, book)
    end

    test "the check questions a cover without artwork, a coarse image and a spine it was not drawn for",
         ctx do
      %{scope: scope, book: book, format: format} = ctx
      checks = fn book -> book |> PhoenixKitBooks.Preflight.check(format) |> elem(1) end

      assert %{check: :cover_unset, level: :warning} =
               Enum.find(checks.(book).findings, &(&1.check == :cover_unset))

      small = image(ctx, book, {600, 900})
      {:ok, book} = Covers.set_image(scope, book, "front", small.uuid)

      assert %{check: :cover_image, slot: "front", have: 101, need: 300} =
               Enum.find(checks.(book).findings, &(&1.check == :cover_image))

      # A portrait image as the whole cover: far too narrow for two pages.
      {:ok, book} = Covers.set_image(scope, book, "wrap", small.uuid)
      {:ok, book} = Covers.change(scope, book, %{"mode" => "one"})

      assert %{check: :cover_spine, level: :error, have: 0} =
               Enum.find(checks.(book).findings, &(&1.check == :cover_spine))
    end
  end
end
