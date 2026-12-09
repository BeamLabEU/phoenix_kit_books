defmodule PhoenixKitBooks.Web.GalleryTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKit.Modules.Storage.Libraries
  alias PhoenixKitBooks.{Books, Chapters, Events, Galleries, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo
  alias PhoenixKitWeb.Components.MediaBrowser

  setup %{conn: conn} do
    scope = fake_scope(user: user_fixture())
    {:ok, book} = Books.create_book(scope, %{title: "Photo book"})
    {:ok, gallery} = Chapters.create_chapter(scope, book, %{kind: "gallery"})
    %{scope: scope, book: book, gallery: gallery, conn: put_test_scope(conn, scope)}
  end

  defp library_photo(book, scope, name \\ "Beach.png") do
    {:ok, library} = Galleries.library(scope, book, create: true)
    hash = String.duplicate("a", 64)

    Repo.insert!(%PhoenixKit.Modules.Storage.File{
      library_uuid: library.uuid,
      original_file_name: name,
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

    # A change is kept as it is made: the panel has no Save button.
    form(view, "#gallery-properties", chapter: %{title: "Plates", include_in_contents: "false"})
    |> render_change()

    assert {:ok, %{include_in_contents: false}} = Chapters.fetch_chapter(book, gallery.uuid)
    refute has_element?(view, "#gallery-properties button")

    refute has_element?(view, "#chapters")
  end

  test "a viewer can see the gallery and cannot edit its properties", ctx do
    %{conn: conn, book: book, gallery: gallery} = ctx
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
    conn = put_test_scope(conn, fake_scope(user: user))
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

    past = DateTime.utc_now() |> DateTime.add(-3600, :second) |> DateTime.truncate(:microsecond)
    book |> Ecto.Changeset.change(updated_at: past) |> Repo.update!()

    assert {:ok, first} = Galleries.update(scope, book, gallery, {:add, [photo.uuid]})

    assert DateTime.compare(Repo.get!(PhoenixKitBooks.Schemas.Book, book.uuid).updated_at, past) ==
             :gt

    assert {:ok, _} = Galleries.update(scope, book, second, {:add, [photo.uuid]})

    assert {:error, :gallery_changed} =
             Galleries.update(scope, book, gallery, {:add, [photo.uuid]})

    {:ok, trashed} = Chapters.trash_chapter(scope, book, first)
    {:ok, restored} = Chapters.restore_chapter(scope, book, trashed)
    assert restored.gallery == first.gallery

    assert Galleries.library_images(scope, book, []) == []
    assert Galleries.library_images(scope, book, ["not-a-uuid"]) == []

    assert {:ok, upper} =
             Galleries.update(scope, book, restored, {:add, [String.upcase(photo.uuid)]})

    assert List.last(upper.gallery["images"])["file"] == photo.uuid
    [img | _] = upper.gallery["images"]

    assert {:error, :gallery_details} =
             Galleries.update(
               scope,
               book,
               upper,
               {:details, img["id"],
                %{"caption" => "bad\0text", "credit" => "", "alt" => "", "position" => "center"}}
             )
  end

  test "Add images opens core's picker on the book's private library", ctx do
    %{conn: conn, scope: scope, book: book, gallery: gallery} = ctx
    {:ok, view, _} = live(conn, Paths.gallery(book.uuid, gallery.uuid))
    id = "#gallery-#{gallery.uuid}"
    assert Libraries.get_hidden_library_by_slug("books-" <> book.uuid) == nil
    view |> element("#{id} button[phx-click=pick]") |> render_click()

    assert %{uuid: library_uuid, visibility: "private"} =
             Libraries.get_hidden_library_by_slug("books-" <> book.uuid)

    assert {:ok, %{uuid: ^library_uuid}} = Galleries.library(scope, book)
    assert has_element?(view, "#{id}-picker #gallery-picker")

    send(view.pid, {MediaBrowser, "gallery-picker", :pick_cancelled})
    refute has_element?(view, "#gallery-picker")
  end

  test "the picker shows this book's images and a pick from another book is refused", ctx do
    %{conn: conn, scope: scope, book: book, gallery: gallery} = ctx
    photo = library_photo(book, scope)
    {:ok, elsewhere} = Books.create_book(scope, %{title: "Another"})
    foreign = library_photo(elsewhere, scope, "Harbour.png")

    {:ok, view, _} = live(conn, Paths.gallery(book.uuid, gallery.uuid))
    id = "#gallery-#{gallery.uuid}"
    html = view |> element("#{id} button[phx-click=pick]") |> render_click()
    assert has_element?(view, "#gallery-picker [phx-value-file-uuid='#{photo.uuid}']")
    refute html =~ foreign.uuid

    send(view.pid, {MediaBrowser, "gallery-picker", {:picked, [foreign.uuid]}})
    assert has_element?(view, "#{id} [role=alert]")
    {:ok, unchanged} = Chapters.fetch_chapter(book, gallery.uuid)
    assert Galleries.settings(unchanged)["images"] == []

    view |> element("#{id} button[phx-click=pick]") |> render_click()
    send(view.pid, {MediaBrowser, "gallery-picker", {:picked, [photo.uuid]}})
    assert has_element?(view, "#{id} figure img")
    refute has_element?(view, "#gallery-picker")
  end

  test "pick, caption, reorder and paginate images on the gallery page", ctx do
    %{conn: conn, scope: scope, book: book, gallery: gallery} = ctx
    photo = library_photo(book, scope)
    {:ok, view, _} = live(conn, Paths.gallery(book.uuid, gallery.uuid))
    id = "#gallery-#{gallery.uuid}"
    view |> element("#{id} button[phx-click=pick]") |> render_click()

    view
    |> element("#gallery-picker [phx-click=click_file][phx-value-file-uuid='#{photo.uuid}']")
    |> render_click()

    view |> element("#gallery-picker [phx-click=pick_confirm]") |> render_click()
    assert has_element?(view, "#{id} figure img")
    refute has_element?(view, "#gallery-picker")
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
    |> form("#{id}-layout",
      gallery: %{
        layout: "stacked",
        fit: "cover",
        captions: false,
        title: false,
        width: "small",
        height: "large",
        vertical: "bottom",
        horizontal: "right",
        caption_place: "over",
        caption_align: "left",
        caption_size: "large",
        caption_style: "regular",
        credits: true,
        credit_line: true
      }
    )
    |> render_change()

    # A credit is shown without its caption, set as the gallery sets captions.
    assert has_element?(
             view,
             "#{id} figcaption.absolute.text-left.text-sm small.block",
             "A. Writer"
           )

    refute has_element?(view, "#{id} figcaption.italic")

    {:ok, untitled} = Chapters.fetch_chapter(book, gallery.uuid)
    assert Galleries.settings(gallery)["title"] == true
    assert untitled.gallery["title"] == false

    assert %{
             "width" => "small",
             "height" => "large",
             "vertical" => "bottom",
             "horizontal" => "right"
           } = untitled.gallery

    # The preview stands the frame where the typeset page will.
    assert has_element?(view, "#{id} .items-end.justify-end > .grid[class~='w-1/2']")

    # A full page: the preview loses its margins and the frame is the page,
    # while the gallery keeps the frame it had.
    view |> form("#{id}-layout", gallery: %{full_page: true}) |> render_change()
    {:ok, full} = Chapters.fetch_chapter(book, gallery.uuid)
    assert %{"full_page" => true, "width" => "small"} = full.gallery
    assert has_element?(view, "#{id} .aspect-\\[2\\/3\\]:not(.p-3) .grid.w-full.h-full")
    assert has_element?(view, "#{id} figcaption.absolute")
    view |> form("#{id}-layout", gallery: %{full_page: false}) |> render_change()
    assert has_element?(view, "#{id} .items-end.justify-end > .grid[class~='w-1/2']")

    # A place the page does not offer is refused, and nothing is written.
    render_change(view, "layout", %{
      "gallery" => %{
        "layout" => "stacked",
        "fit" => "cover",
        "captions" => "false",
        "title" => "false",
        "width" => "huge",
        "height" => "large",
        "vertical" => "bottom",
        "horizontal" => "right"
      }
    })

    {:ok, kept} = Chapters.fetch_chapter(book, gallery.uuid)
    assert kept.gallery["width"] == "small"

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
