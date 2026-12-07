defmodule PhoenixKitBooks.Web.BookLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKitBooks.{Books, Chapters, Paths}
  alias PhoenixKitBooks.Schemas.Member
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    {:ok, book} = Books.create_book(scope, %{"title" => "Presses"})
    %{conn: put_test_scope(conn, scope), scope: scope, book: book}
  end

  defp titles(book), do: book |> Chapters.list_chapters() |> Enum.map(& &1.title)

  defp chapter(scope, book, title) do
    {:ok, chapter} = Chapters.create_chapter(scope, book, %{"title" => title})
    chapter
  end

  defp stranger(conn) do
    user = user_fixture()
    put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))
  end

  defp viewer(conn, book) do
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: "viewer"})
    put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))
  end

  describe "opening a book" do
    test "shows the chapters in order", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")
      chapter(scope, book, "Two")

      {:ok, _view, html} = live(conn, Paths.book(book.uuid))

      assert html =~ "2 chapters"
      assert html =~ ~r/One.*Two/s
      refute html =~ "<h1"
    end

    test "shows committed word and character counts for each chapter", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      one = chapter(scope, book, "One")
      two = chapter(scope, book, "Two")
      {:ok, saved} = Chapters.save_chapter(scope, book, one, "Cafe\u0301 noir.\n")
      {:ok, changed} = Chapters.save_chapter(scope, book, saved, "New")
      {:ok, _} = Chapters.restore_revision(scope, book, changed, 1)

      {:ok, view, _} = live(conn, Paths.book(book.uuid))
      assert has_element?(view, "#chapter-#{one.uuid}", "2 words")
      assert has_element?(view, "#chapter-#{one.uuid}", "10 characters")
      assert has_element?(view, "#chapter-#{two.uuid}", "0 characters")
    end

    test "a book without chapters says so", %{conn: conn, book: book} do
      {:ok, _view, html} = live(conn, Paths.book(book.uuid))
      assert html =~ "The outline is empty"
    end

    test "someone who is not a member is sent back to the list", %{conn: conn, book: book} do
      assert {:error, {:live_redirect, %{to: to, flash: flash}}} =
               live(stranger(conn), Paths.book(book.uuid))

      assert to == Paths.index()
      assert flash["error"] =~ "does not exist"
    end

    test "so is anyone asking for a book that is not there", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: _}}} = live(conn, Paths.book("nope"))
    end

    test "a viewer reads the list and gets no controls", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")

      {:ok, view, html} = live(viewer(conn, book), Paths.book(book.uuid))

      assert html =~ "One"
      refute has_element?(view, "#new-chapter-form")
      refute has_element?(view, "#book-properties")
      refute has_element?(view, "[data-row-menu-trigger]")
      refute has_element?(view, "[phx-hook=SortableGrid]")
      refute has_element?(view, "button[phx-click=trash_chapter]")
    end
  end

  describe "outline items" do
    test "the generated contents follows order, eligibility and heading depth", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      preface = chapter(scope, book, "Before the book")
      {:ok, _} = Chapters.rename_chapter(scope, book, preface, %{kind: "preface"})
      {:ok, toc} = Chapters.create_chapter(scope, book, %{kind: "contents"})
      body = chapter(scope, book, "The press")
      {:ok, _} = Chapters.save_chapter(scope, book, body, "## Early *printing*\n\n### Mainz\n")

      {:ok, _} =
        Chapters.create_chapter(scope, book, %{
          title: "Dedication",
          kind: "section",
          include_in_contents: false
        })

      {:ok, view, _} = live(conn, Paths.outline_item(book.uuid, toc.uuid))
      assert has_element?(view, "#outline-preview li", "Before the book")
      refute has_element?(view, "#outline-preview li", "Dedication")
      refute has_element?(view, "#outline-preview li", "Table of contents")
      refute has_element?(view, "#outline-preview li", "Early printing")
      form(view, "#contents-settings", contents: %{depth: "2"}) |> render_change()
      assert has_element?(view, "#outline-preview li", "Early printing")
      refute has_element?(view, "#outline-preview li", "Mainz")
      view |> element("#chapter-#{toc.uuid} button[phx-value-to=up]") |> render_click()
      assert has_element?(view, "#outline-preview li", "Before the book")
    end

    test "switching through table of contents keeps an explicit contents choice", ctx do
      %{conn: conn, book: book} = ctx
      {:ok, view, _} = live(conn, Paths.book(book.uuid))
      view |> element("#new-outline-item") |> render_click()

      view
      |> form("#new-chapter-form", chapter: %{kind: "chapter", include_in_contents: "false"})
      |> render_change()

      view |> form("#new-chapter-form", chapter: %{kind: "contents"}) |> render_change()

      view
      |> form("#new-chapter-form", chapter: %{kind: "chapter", title: "Hidden"})
      |> render_submit()

      assert [%{title: "Hidden", include_in_contents: false}] = Chapters.list_chapters(book)
    end

    test "authors can add a custom-titled glossary and edit it in Leaf", ctx do
      %{conn: conn, book: book} = ctx
      {:ok, view, _} = live(conn, Paths.book(book.uuid))

      view |> element("#new-outline-item") |> render_click()

      form(view, "#new-chapter-form", chapter: %{title: "Words of the trade", kind: "glossary"})
      |> render_submit()

      assert [%{kind: "glossary"} = glossary] = Chapters.list_chapters(book)

      assert has_element?(
               view,
               ~s|a[href="#{Paths.chapter(book.uuid, glossary.uuid)}"]|,
               "Words of the trade"
             )
    end

    test "generated items use metadata and cannot receive drafts or chapter text", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      {:ok, copyright} = Chapters.create_chapter(scope, book, %{kind: "copyright_page"})
      {:ok, view, _} = live(conn, Paths.book(book.uuid))
      assert has_element?(view, ~s|a[href="#{Paths.property_section(book.uuid, "copyright")}"]|)
      {:ok, properties, _} = live(conn, Paths.property_section(book.uuid, "copyright"))
      assert has_element?(properties, "#section-tab-copyright[aria-selected=true]")
      assert {:error, :generated_page} = Chapters.save_chapter(scope, book, copyright, "text")
      assert {:error, :generated_page} = PhoenixKitBooks.Drafts.open(scope, book, copyright)

      assert {:error, %Ecto.Changeset{}} =
               Chapters.create_chapter(scope, book, %{kind: "copyright_page"})

      {:ok, trashed} = Chapters.trash_chapter(scope, book, copyright)
      {:ok, _} = Chapters.create_chapter(scope, book, %{kind: "copyright_page"})
      assert {:error, %Ecto.Changeset{}} = Chapters.restore_chapter(scope, book, trashed)
    end
  end

  describe "the book's summary" do
    test "shares one row with the tabs: language, size and the way to the properties", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      {:ok, one} = Chapters.create_chapter(scope, book, %{title: "One"})
      {:ok, _} = Chapters.save_chapter(scope, book, one, "Three short words")
      {:ok, _} = Chapters.create_chapter(scope, book, %{title: "Foreword", kind: "preface"})

      {:ok, view, _} = live(conn, Paths.book(book.uuid))
      assert has_element?(view, "#book-header #book-tabs a.tab-active")
      assert has_element?(view, "#book-header #book-summary", "1 chapter")
      assert has_element?(view, "#book-summary", "3 words")
      assert has_element?(view, "#book-summary .badge", book.language)
      assert has_element?(view, ~s|a#book-properties[href="#{Paths.properties(book.uuid)}"]|)
    end
  end

  describe "chapters" do
    test "adds a chapter at the end", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      refute has_element?(view, "#new-chapter-form")
      view |> element("#new-outline-item") |> render_click()

      assert has_element?(
               view,
               "#new-chapter-form-dialog #new-chapter-form > :first-child input[name='chapter[title]']"
             )

      html = view |> form("#new-chapter-form", chapter: %{title: "Two"}) |> render_submit()

      refute has_element?(view, "#new-chapter-form")
      assert html =~ "Two"
      assert titles(book) == ["One", "Two"]
      assert_activity_logged("chapter.created")
    end

    test "a chapter needs a title", %{conn: conn, book: book} do
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> element("#new-outline-item") |> render_click()
      view |> form("#new-chapter-form", chapter: %{title: " "}) |> render_submit()

      assert has_element?(view, "#new-chapter-form")
      view |> element("#new-chapter-form button[phx-click=cancel_new_item]") |> render_click()
      refute has_element?(view, "#new-chapter-form")
      assert titles(book) == []
    end

    test "renames a chapter", %{conn: conn, scope: scope, book: book} do
      one = chapter(scope, book, "One")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> element("#chapter-#{one.uuid} button[phx-click=rename_chapter]") |> render_click()

      view
      |> form("#rename-chapter-#{one.uuid}", chapter: %{title: "Mainz"})
      |> render_submit()

      assert titles(book) == ["Mainz"]
      assert_activity_logged("chapter.renamed", resource_uuid: one.uuid)
    end

    test "dropping an item updates its position, numbering and the open contents", ctx do
      %{conn: conn, scope: scope, book: book} = ctx
      one = chapter(scope, book, "One")
      {:ok, toc} = Chapters.create_chapter(scope, book, %{kind: "contents"})
      two = chapter(scope, book, "Two")
      {:ok, view, _} = live(conn, Paths.outline_item(book.uuid, toc.uuid))

      list = element(view, "#chapters [data-sortable-event=reorder_chapters]")
      assert has_element?(view, "[data-id='#{two.uuid}'] .pk-drag-handle")
      render_hook(list, "reorder_chapters", %{"ordered_ids" => [two.uuid, one.uuid, toc.uuid]})

      assert titles(book) == ["Two", "One", toc.title]
      assert has_element?(view, "#outline-preview li:first-child a span", "1.")
      assert has_element?(view, "#outline-preview li:first-child a", "Two")
      assert has_element?(view, "#outline-actions-#{two.uuid} [phx-value-to=up][disabled]")
      assert_activity_logged("chapter.reordered", resource_uuid: book.uuid)

      render_hook(list, "reorder_chapters", %{"ordered_ids" => [two.uuid, one.uuid]})
      assert titles(book) == ["Two", "One", toc.title]
      assert has_element?(view, "#chapters [data-id='#{toc.uuid}']")
    end

    test "moves a chapter up and down", %{conn: conn, scope: scope, book: book} do
      chapter(scope, book, "One")
      two = chapter(scope, book, "Two")
      chapter(scope, book, "Three")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> element("#chapter-#{two.uuid} button[phx-value-to=up]") |> render_click()
      assert titles(book) == ["Two", "One", "Three"]

      view |> element("#chapter-#{two.uuid} button[phx-value-to=down]") |> render_click()
      view |> element("#chapter-#{two.uuid} button[phx-value-to=down]") |> render_click()
      assert titles(book) == ["One", "Three", "Two"]
    end

    test "trashes a chapter and restores it", %{conn: conn, scope: scope, book: book} do
      one = chapter(scope, book, "One")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      view |> element("#chapter-#{one.uuid} button[phx-click=trash_chapter]") |> render_click()
      assert titles(book) == []
      assert has_element?(view, "#trashed-chapter-#{one.uuid}")
      assert_activity_logged("chapter.trashed", resource_uuid: one.uuid)

      view
      |> element("#trashed-chapter-#{one.uuid} button[phx-click=restore_chapter]")
      |> render_click()

      assert titles(book) == ["One"]
    end
  end

  describe "events made by hand" do
    test "a viewer cannot add, move or trash a chapter", %{conn: conn, scope: scope, book: book} do
      one = chapter(scope, book, "One")
      two = chapter(scope, book, "Two")
      {:ok, view, _html} = live(viewer(conn, book), Paths.book(book.uuid))

      render_submit(view, "add_chapter", %{"chapter" => %{"title" => "Three"}})
      render_click(view, "move_chapter", %{"uuid" => one.uuid, "to" => "down"})
      render_hook(view, "reorder_chapters", %{"ordered_ids" => [two.uuid, one.uuid]})
      render_click(view, "trash_chapter", %{"uuid" => one.uuid})

      assert titles(book) == ["One", "Two"]
    end

    test "a chapter of another book is not touched", %{conn: conn, scope: scope, book: book} do
      {:ok, elsewhere} = Books.create_book(scope, %{"title" => "Elsewhere"})
      theirs = chapter(scope, elsewhere, "Theirs")
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      render_click(view, "trash_chapter", %{"uuid" => theirs.uuid})

      assert titles(elsewhere) == ["Theirs"]
    end

    test "losing access sends the caller back to the list", %{conn: conn, book: book} do
      conn = viewer(conn, book)
      {:ok, view, _html} = live(conn, Paths.book(book.uuid))

      Repo.delete_all(Member)

      render_click(view, "move_chapter", %{"uuid" => Ecto.UUID.generate(), "to" => "up"})
      assert_redirect(view, Paths.index())
    end
  end
end
