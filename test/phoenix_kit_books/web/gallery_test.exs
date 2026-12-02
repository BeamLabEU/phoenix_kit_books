defmodule PhoenixKitBooks.Web.GalleryTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKit.Modules.Storage
  alias PhoenixKit.Modules.Storage.Libraries
  alias PhoenixKitBooks.{Books, Chapters, Events, Galleries, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    scope = fake_scope(user_uuid: user_fixture().uuid)
    {:ok, book} = Books.create_book(scope, %{title: "Photo book"})
    {:ok, gallery} = Chapters.create_chapter(scope, book, %{kind: "gallery"})
    %{scope: scope, book: book, gallery: gallery, conn: put_test_scope(conn, scope)}
  end

  defp library_photo(book, scope) do
    slug = "books-" <> book.uuid

    {:ok, library} =
      Libraries.create_system_library(%{name: slug, slug: slug}, hidden: true, audit: false)

    hash = String.duplicate("a", 64)

    Repo.insert!(%PhoenixKit.Modules.Storage.File{
      library_uuid: library.uuid,
      original_file_name: "Beach.png",
      file_name: "photo.png",
      mime_type: "image/png",
      file_type: "image",
      ext: "png",
      file_checksum: hash,
      user_file_checksum: Ecto.UUID.generate(),
      size: 130,
      user_uuid: Books.user_uuid(scope),
      status: "active"
    })
  end

  test "both outline links and old bookmarks open the same gallery editor", ctx do
    %{conn: conn, book: book, gallery: gallery} = ctx
    path = Paths.gallery(book.uuid, gallery.uuid)
    {:ok, outline, _} = live(conn, Paths.book(book.uuid))
    row = "#chapter-#{gallery.uuid}"
    assert has_element?(outline, "#{row} a[href='#{path}']", gallery.title)
    assert has_element?(outline, "#{row} [role=menuitem][href='#{path}']", "Edit gallery")
    refute has_element?(outline, "#{row} button[phx-click=rename_chapter]")

    assert {:error, {:live_redirect, %{to: ^path}}} =
             live(conn, Paths.outline_item(book.uuid, gallery.uuid))

    assert {:error, {:live_redirect, %{to: ^path}}} =
             live(conn, Paths.chapter(book.uuid, gallery.uuid))

    {:ok, view, _} = live(conn, path)

    form(view, "#gallery-properties", chapter: %{title: "Plates", include_in_contents: "true"})
    |> render_submit()

    assert {:ok, %{title: "Plates", include_in_contents: true}} =
             Chapters.fetch_chapter(book, gallery.uuid)

    refute has_element?(view, "#chapters")
  end

  test "a viewer can see the gallery and cannot edit its properties", ctx do
    %{conn: conn, book: book, gallery: gallery} = ctx
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
    conn = put_test_scope(conn, fake_scope(user_uuid: user.uuid))
    {:ok, view, _} = live(conn, Paths.gallery(book.uuid, gallery.uuid))
    refute has_element?(view, "#gallery-properties")
    refute has_element?(view, "button[phx-click=pick]")
    render_submit(view, "properties", %{"chapter" => %{"title" => "Changed"}})
    assert {:ok, %{title: "Gallery"}} = Chapters.fetch_chapter(book, gallery.uuid)
  end

  test "one library serves separate galleries and excludes another book", ctx do
    %{scope: scope, book: book, gallery: gallery} = ctx
    photo = library_photo(book, scope)
    {:ok, second} = Chapters.create_chapter(scope, book, %{kind: "gallery"})
    {:ok, elsewhere} = Books.create_book(scope, %{title: "Another"})
    {:ok, other} = Chapters.create_chapter(scope, elsewhere, %{kind: "gallery"})

    assert {:error, :gallery_image} =
             Galleries.update(scope, elsewhere, other, {:add, [photo.uuid]})

    assert {:error, :not_found} =
             Galleries.update(fake_scope(), book, gallery, {:add, [photo.uuid]})

    assert {:ok, first} = Galleries.update(scope, book, gallery, {:add, [photo.uuid]})
    assert {:ok, _} = Galleries.update(scope, book, second, {:add, [photo.uuid]})

    assert {:error, :gallery_changed} =
             Galleries.update(scope, book, gallery, {:add, [photo.uuid]})

    {:ok, trashed} = Chapters.trash_chapter(scope, book, first)
    {:ok, restored} = Chapters.restore_chapter(scope, book, trashed)
    assert restored.gallery == first.gallery
  end

  test "uploaded images go directly to the book's private library", ctx do
    %{conn: conn, book: book, gallery: gallery} = ctx
    dir = Path.join(System.tmp_dir!(), "books-gallery-test-" <> Ecto.UUID.generate())
    on_exit(fn -> File.rm_rf!(dir) end)
    Repo.update_all(Storage.Bucket, set: [enabled: false])

    {:ok, _bucket} =
      Storage.create_bucket(%{
        name: "Gallery test",
        provider: "local",
        endpoint: dir
      })

    {:ok, view, _} = live(conn, Paths.gallery(book.uuid, gallery.uuid))
    id = "#gallery-#{gallery.uuid}"
    view |> element("#{id} button[phx-click=pick]") |> render_click()

    png =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jCxoAAAAASUVORK5CYII="
      )

    upload =
      file_input(view, "#{id}-upload", :images, [
        %{name: "sample.png", content: png, type: "image/png"}
      ])

    render_upload(upload, "sample.png")
    view |> form("#{id}-upload") |> render_submit()
    assert has_element?(view, "#{id} figure img")
    {:ok, current} = Chapters.fetch_chapter(book, gallery.uuid)
    [image] = current.gallery["images"]
    file = Repo.get!(PhoenixKit.Modules.Storage.File, image["file"])

    assert %{uuid: uuid, visibility: "private"} =
             Libraries.get_hidden_library_by_slug("books-" <> book.uuid)

    assert file.library_uuid == uuid
    [stored] = Galleries.library_images(ctx.scope, book, [file.uuid])
    assert response(get(conn, stored.url), 200) == png
  end

  test "pick, caption, reorder and paginate images on the gallery page", ctx do
    %{conn: conn, scope: scope, book: book, gallery: gallery} = ctx
    photo = library_photo(book, scope)
    {:ok, view, _} = live(conn, Paths.gallery(book.uuid, gallery.uuid))
    id = "#gallery-#{gallery.uuid}"
    view |> element("#{id} button[phx-click=pick]") |> render_click()
    view |> form("#{id}-library", %{"files" => [photo.uuid]}) |> render_submit()
    assert has_element?(view, "#{id} figure img")
    {:ok, current} = Chapters.fetch_chapter(book, gallery.uuid)
    [image] = current.gallery["images"]
    view |> element("#actions-#{image["id"]} button[phx-click=edit_image]") |> render_click()

    view
    |> form("#image-#{image["id"]}",
      image: %{caption: "At sea", alt: "Waves", credit: "A. Writer", position: "top"}
    )
    |> render_submit()

    assert has_element?(view, "#{id} figcaption", "At sea")
    {:ok, current} = Chapters.fetch_chapter(book, gallery.uuid)
    {:ok, updated} = Galleries.update(scope, book, current, {:add, List.duplicate(photo.uuid, 4)})
    Events.book_changed(book.uuid)

    view
    |> form("#{id}-layout", gallery: %{layout: "stacked", fit: "cover", captions: false})
    |> render_change()

    assert has_element?(view, "#{id} p", "Page 3")
    refute has_element?(view, "#{id} p", "Page 4")
    refute has_element?(view, "#{id} figcaption", "At sea")
    assert has_element?(view, "#{id} figure img[alt=Waves].object-cover")
    order = Enum.reverse(Enum.map(updated.gallery["images"], & &1["id"]))

    assert has_element?(view, "#{id} [data-sortable-event=order] .sortable-item img")

    view
    |> element("#{id} [data-sortable-event=order]")
    |> render_hook("order", %{"ordered_ids" => order})

    {:ok, current} = Chapters.fetch_chapter(book, gallery.uuid)
    assert Enum.map(current.gallery["images"], & &1["id"]) == order
    assert List.last(current.gallery["images"])["caption"] == "At sea"
  end
end
