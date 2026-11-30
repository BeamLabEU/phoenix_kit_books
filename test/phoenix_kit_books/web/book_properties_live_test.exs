defmodule PhoenixKitBooks.Web.BookPropertiesLiveTest do
  use PhoenixKitBooks.LiveCase

  alias PhoenixKit.Modules.Languages
  alias PhoenixKitBooks.{Books, Paths}
  alias PhoenixKitBooks.Schemas.{Book, Member}
  alias PhoenixKitBooks.Test.Repo

  setup %{conn: conn} do
    user = user_fixture()
    scope = fake_scope(user_uuid: user.uuid, email: user.email)
    %{conn: put_test_scope(conn, scope), scope: scope}
  end

  defp two_languages(_ctx) do
    {:ok, _} = Languages.enable_system()
    {:ok, _} = Languages.add_language("et")
    :ok
  end

  defp book(scope, attrs \\ %{}) do
    {:ok, book} = Books.create_book(scope, Map.merge(%{"title" => "Presses"}, attrs))
    book
  end

  defp reload(scope, book) do
    {:ok, book} = Books.fetch_book(scope, book.uuid)
    book
  end

  defp member(conn, book, role) do
    user = user_fixture()
    Repo.insert!(%Member{book_uuid: book.uuid, user_uuid: user.uuid, role: role})
    put_test_scope(conn, fake_scope(user_uuid: user.uuid, email: user.email))
  end

  # The tab switch is debounced through a message to the page.
  defp switch_to(view, lang) do
    render_click(view, "switch_language", %{"lang" => lang})
    send(view.pid, {:__multilang_apply_lang__, lang})
    render(view)
  end

  describe "a new book" do
    test "is created from the title page and opened", %{conn: conn, scope: scope} do
      {:ok, view, html} = live(conn, Paths.new_book())

      assert html =~ "Title page"
      assert html =~ "Copyright page"
      assert html =~ "Discovery"
      refute html =~ "<h1"

      {:error, {:live_redirect, %{to: to}}} =
        view
        |> form("#book-properties-form",
          book: %{title: "Presses", subtitle: "How printing began"}
        )
        |> render_submit()

      assert [book] = Books.list_books(scope)
      assert to == Paths.book(book.uuid)
      assert book.title == "Presses"
      assert book.subtitle == "How printing began"
      assert book.role == "owner"
      assert_activity_logged("book.created", resource_uuid: book.uuid)
    end

    test "needs a title, and says so", %{conn: conn, scope: scope} do
      {:ok, view, _html} = live(conn, Paths.new_book())

      html = view |> form("#book-properties-form", book: %{title: " "}) |> render_submit()

      assert html =~ "flash-error"
      assert Books.list_books(scope) == []
    end

    test "nobody signed in is sent away", _ctx do
      conn = Plug.Test.init_test_session(Phoenix.ConnTest.build_conn(), %{})
      assert {:error, {:live_redirect, %{to: to}}} = live(conn, Paths.new_book())
      assert to == Paths.index()
    end
  end

  describe "editing" do
    test "an owner can select translation languages, reopen and clear them", %{
      conn: conn,
      scope: scope
    } do
      book = book(scope)
      {:ok, view, _} = live(conn, Paths.properties(book.uuid))

      render_hook(view, "search_languages", %{"q" => "eesti", "limit" => 10})
      assert_push_event(view, "language_results", %{results: [%{uuid: "et"}]})
      render_hook(view, "add_language", %{"uuid" => "et"})
      render_hook(view, "add_language", %{"uuid" => "fr-FR"})
      assert has_element?(view, "#selected-translation-languages li", "Estonian")
      view |> form("#book-properties-form") |> render_submit()

      assert reload(scope, book).settings["translation_languages"] == ["et", "fr-FR"]
      {:ok, reopened, _} = live(conn, Paths.properties(book.uuid))
      assert has_element?(reopened, "#selected-translation-languages li", "Estonian")
      assert has_element?(reopened, "#selected-translation-languages li", "French")

      for code <- ["et", "fr-FR"] do
        reopened |> element("button[phx-value-code='#{code}']") |> render_click()
      end

      reopened |> form("#book-properties-form") |> render_submit()
      assert reload(scope, book).settings["translation_languages"] == []
    end

    test "saves every section with one Save", %{conn: conn, scope: scope} do
      book = book(scope)
      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))

      {:error, {:live_redirect, %{to: to}}} =
        redirect =
        view
        |> form("#book-properties-form",
          book: %{
            title: "Presses",
            series: "Trades",
            series_number: "3",
            edition: "Second edition",
            published_year: "2026",
            publisher: "Kirjastus",
            publisher_place: "Tallinn",
            copyright_holder: "Anna Kask",
            copyright_year: "2025",
            rights: "All rights reserved.",
            credits: "Cover: J. Tamm",
            description: "A history of the press.",
            keywords: "printing, history",
            subjects: "HIS000000",
            audience: "General readers"
          }
        )
        |> render_submit()

      assert to == Paths.book(book.uuid)
      {:ok, _book_page, html} = follow_redirect(redirect, conn)
      assert html =~ "properties were saved"
      saved = reload(scope, book)

      assert %Book{
               series: "Trades",
               series_number: "3",
               edition: "Second edition",
               published_year: 2026,
               publisher: "Kirjastus",
               publisher_place: "Tallinn",
               copyright_holder: "Anna Kask",
               copyright_year: 2025,
               rights: "All rights reserved.",
               credits: "Cover: J. Tamm",
               description: "A history of the press.",
               keywords: "printing, history",
               subjects: "HIS000000",
               audience: "General readers"
             } = saved

      assert_activity_logged("book.updated", resource_uuid: book.uuid)
    end

    test "opened from the books list, Save and Cancel go back to the list", ctx do
      %{conn: conn, scope: scope} = ctx
      book = book(scope)

      {:ok, list, _html} = live(conn, Paths.index())
      link = ~s|#book-#{book.uuid} a[href="#{Paths.properties(book.uuid, from: :list)}"]|
      assert has_element?(list, link)

      {:ok, view, _html} = live(conn, Paths.properties(book.uuid, from: :list))
      assert has_element?(view, ~s|a#cancel-properties[href="#{Paths.index()}"]|)

      assert {:error, {:live_redirect, %{to: to}}} =
               view |> form("#book-properties-form", book: %{subtitle: "S"}) |> render_submit()

      assert to == Paths.index()
      assert reload(scope, book).subtitle == "S"
    end

    test "the edition is optional", %{conn: conn, scope: scope} do
      book = book(scope, %{"edition" => "Second edition"})
      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))

      view |> form("#book-properties-form", book: %{edition: ""}) |> render_submit()

      assert reload(scope, book).edition == nil
    end

    test "switches section without losing what was typed", %{conn: conn, scope: scope} do
      book = book(scope)
      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))

      view |> form("#book-properties-form", book: %{subtitle: "Typed"}) |> render_change()
      html = view |> element("#section-tab-copyright") |> render_click()
      assert html =~ ~s|id="section-tab-copyright" aria-selected="true"|

      view |> form("#book-properties-form", book: %{publisher: "Kirjastus"}) |> render_submit()

      assert %{subtitle: "Typed", publisher: "Kirjastus"} = reload(scope, book)
    end

    test "a refused save opens the section with the error", %{conn: conn, scope: scope} do
      book = book(scope)
      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))

      html =
        view |> form("#book-properties-form", book: %{copyright_year: "99999"}) |> render_submit()

      assert html =~ ~s|id="section-tab-copyright" aria-selected="true"|
      assert reload(scope, book).copyright_year == nil
    end

    test "an editor and a stranger cannot open it", %{conn: conn, scope: scope} do
      book = book(scope)

      assert {:error, {:live_redirect, %{to: to}}} =
               live(member(conn, book, "editor"), Paths.properties(book.uuid))

      assert to == Paths.book(book.uuid)

      stranger = user_fixture()
      conn = put_test_scope(conn, fake_scope(user_uuid: stranger.uuid, email: stranger.email))
      assert {:error, {:live_redirect, %{to: to}}} = live(conn, Paths.properties(book.uuid))
      assert to == Paths.index()
    end

    test "an owner who lost the book before saving changes nothing", %{conn: conn, scope: scope} do
      book = book(scope)
      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))
      Repo.delete_all(Member)

      view |> form("#book-properties-form", book: %{title: "Mine now"}) |> render_submit()

      assert Repo.get!(Book, book.uuid).title == "Presses"
    end
  end

  describe "contributors" do
    test "are added, ordered and saved, and an empty row is dropped", ctx do
      %{conn: conn, scope: scope} = ctx
      book = book(scope)
      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))

      for _ <- 1..3, do: view |> element("#add-contributor") |> render_click()

      render_change(view, "validate", %{
        "book" => %{
          "title" => "Presses",
          "contributors" => %{
            "0" => %{"role" => "author", "name" => "Anna Kask"},
            "1" => %{"role" => "translator", "name" => "Jaan Tamm"},
            "2" => %{"role" => "author", "name" => ""}
          }
        }
      })

      view |> element("#contributor-1 button[phx-value-to=up]") |> render_click()
      render_submit(view, "save", %{"book" => %{"title" => "Presses"}})

      assert [
               %{"role" => "translator", "name" => "Jaan Tamm"},
               %{"role" => "author", "name" => "Anna Kask"}
             ] = reload(scope, book).contributors
    end

    test "one is removed", %{conn: conn, scope: scope} do
      book =
        book(scope, %{
          "contributors" => [
            %{"role" => "author", "name" => "Anna Kask"},
            %{"role" => "editor", "name" => "Jaan Tamm"}
          ]
        })

      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))

      view |> element("#contributor-0 button[phx-click=remove_contributor]") |> render_click()
      render_submit(view, "save", %{"book" => %{"title" => "Presses"}})

      assert [%{"name" => "Jaan Tamm"}] = reload(scope, book).contributors
    end

    test "an unknown role is refused", %{scope: scope} do
      assert {:error, changeset} =
               Books.create_book(scope, %{
                 "title" => "T",
                 "contributors" => [%{"role" => "king", "name" => "X"}]
               })

      assert %{contributors: [_]} = errors_on_changeset(changeset)
    end
  end

  describe "with two site languages" do
    setup :two_languages

    test "shows a tab per language and a select for the primary language", %{conn: conn} do
      {:ok, view, html} = live(conn, Paths.new_book())

      assert html =~ "English"
      assert html =~ "Estonian"
      assert has_element?(view, ~s|select[name="book[language]"]|)
    end

    test "keeps each language's texts and names apart", %{conn: conn, scope: scope} do
      book = book(scope, %{"contributors" => [%{"role" => "author", "name" => "Yuri Lotman"}]})
      {:ok, view, _html} = live(conn, Paths.properties(book.uuid))

      render_change(view, "validate", %{
        "book" => %{"title" => "Presses", "description" => "A history."}
      })

      html = switch_to(view, "et")
      assert html =~ ~s|name="book[contributors][0][name_in]"|
      refute html =~ ~s|name="book[contributors][0][role]"|

      render_submit(view, "save", %{
        "book" => %{
          "lang_title" => "Trükipressid",
          "lang_description" => "Ajalugu.",
          "contributors" => %{"0" => %{"name_in" => "Juri Lotman"}}
        }
      })

      saved = reload(scope, book)
      assert saved.title == "Presses"
      assert saved.description == "A history."
      assert Book.title_in(saved, "et") == "Trükipressid"
      assert Book.text_in(saved, :description, "et") == "Ajalugu."
      assert Book.text_in(saved, :description, "ru") == "A history."
      assert Book.contributors_in(saved, "et") == [%{role: "author", name: "Juri Lotman"}]
      assert Book.contributors_in(saved, "en-US") == [%{role: "author", name: "Yuri Lotman"}]
    end

    test "a new book still needs its title in the main language", ctx do
      %{conn: conn, scope: scope} = ctx
      {:ok, view, _html} = live(conn, Paths.new_book())
      switch_to(view, "et")

      render_submit(view, "save", %{"book" => %{"lang_title" => "Trükipressid"}})

      assert Books.list_books(scope) == []
    end
  end

  describe "Book" do
    test "text_in/3 matches a base code to a stored dialect and falls back" do
      book = %Book{
        title: "Presses",
        subtitle: nil,
        data: %{"et-EE" => %{"_title" => "Trükipressid", "_subtitle" => ""}}
      }

      assert Book.title_in(book, "et") == "Trükipressid"
      assert Book.title_in(book, "et-EE") == "Trükipressid"
      assert Book.title_in(book, "ru") == "Presses"
      assert Book.title_in(book, nil) == "Presses"
      assert Book.text_in(book, :subtitle, "et") == nil
    end

    test "changeset/2 refuses data that is not strings per language" do
      refute Book.changeset(%Book{}, %{title: "T", data: %{"et" => %{"_title" => %{"a" => 1}}}}).valid?

      refute Book.changeset(%Book{}, %{title: "T", data: %{"et" => [1, 2]}}).valid?

      long = String.duplicate("a", 5001)
      refute Book.changeset(%Book{}, %{title: "T", data: %{"et" => %{"_title" => long}}}).valid?

      assert Book.changeset(%Book{}, %{
               title: "T",
               data: %{"_primary_language" => "en", "et" => %{"_title" => "P"}}
             }).valid?
    end
  end

  defp errors_on_changeset(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, _opts} -> message end)
  end
end
