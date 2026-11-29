defmodule PhoenixKitBooks.Web.BookLive do
  @moduledoc """
  One book (`/admin/books/:uuid`): its title and its chapters in reading
  order.

  A member who may write adds, renames, reorders and trashes chapters here; a
  viewer reads the list. Every event fetches the book again with the caller's
  scope, so a role that changed since the page loaded is the one that counts,
  and a book the caller may no longer open sends them back to the list.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKitBooks.{Books, Chapters, Errors, Events, Paths}
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitBooks.Web.{Activity, BookForm}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       viewing: BookForm.viewing_language(),
       page_title: gettext("Book"),
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       book: nil,
       chapters: [],
       trashed_chapters: [],
       chapter_form: new_chapter_form(),
       renaming: nil,
       rename_form: nil,
       subscribed: nil
     )}
  end

  @impl true
  def handle_params(%{"uuid" => uuid}, _uri, socket) do
    case Books.fetch_book(scope(socket), uuid) do
      {:ok, book} -> {:noreply, socket |> subscribe(book) |> put_book(book) |> load_chapters()}
      {:error, :not_found} -> {:noreply, gone(socket)}
    end
  end

  @impl true
  # Somebody else changed this book: show it as it is now, if the caller may
  # still open it.
  def handle_info({event, payload}, socket)
      when event in [:books_chapter_saved, :books_book_changed] do
    if Events.own?(payload) or is_nil(socket.assigns.book) do
      {:noreply, socket}
    else
      with_book(socket, fn book -> {:noreply, socket |> put_book(book) |> load_chapters()} end)
    end
  end

  # ── Chapters ───────────────────────────────────────────────────────

  @impl true
  def handle_event("validate_chapter", %{"chapter" => params}, socket) do
    changeset = %Chapter{} |> Chapters.change_chapter(params) |> Map.put(:action, :validate)
    {:noreply, assign(socket, :chapter_form, to_form(changeset))}
  end

  def handle_event("add_chapter", %{"chapter" => params}, socket) do
    with_book(socket, fn book ->
      case Chapters.create_chapter(scope(socket), book, params) do
        {:ok, chapter} ->
          Activity.log(socket, "chapter.created", "chapter", chapter.uuid, %{book_uuid: book.uuid})

          Events.book_changed(book.uuid)

          {:noreply, socket |> assign(:chapter_form, new_chapter_form()) |> load_chapters()}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply, assign(socket, :chapter_form, to_form(Map.put(changeset, :action, :insert)))}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, Errors.message(reason))}
      end
    end)
  end

  def handle_event("rename_chapter", %{"uuid" => uuid}, socket) do
    case Enum.find(socket.assigns.chapters, &(&1.uuid == uuid)) do
      nil ->
        {:noreply, socket}

      chapter ->
        {:noreply,
         assign(socket,
           renaming: uuid,
           rename_form: rename_form(Chapters.change_chapter(chapter))
         )}
    end
  end

  def handle_event("cancel_rename", _params, socket) do
    {:noreply, assign(socket, renaming: nil, rename_form: nil)}
  end

  def handle_event("save_chapter_title", %{"chapter" => params}, socket) do
    with_chapter(socket, socket.assigns.renaming, [], fn book, chapter ->
      case Chapters.rename_chapter(scope(socket), book, chapter, params) do
        {:ok, renamed} ->
          Activity.log(socket, "chapter.renamed", "chapter", renamed.uuid, %{book_uuid: book.uuid})

          Events.book_changed(book.uuid)

          {:noreply, socket |> assign(renaming: nil, rename_form: nil) |> load_chapters()}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:noreply,
           assign(socket, :rename_form, rename_form(Map.put(changeset, :action, :update)))}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, Errors.message(reason))}
      end
    end)
  end

  def handle_event("move_chapter", %{"uuid" => uuid, "to" => direction}, socket)
      when direction in ["up", "down"] do
    with_book(socket, fn book ->
      # The order is computed from the database, not from the list this page
      # rendered: another member may have added or moved a chapter since.
      uuids = book |> Chapters.list_chapters() |> Enum.map(& &1.uuid) |> move(uuid, direction)

      case Chapters.reorder_chapters(scope(socket), book, uuids) do
        :ok ->
          Activity.log(socket, "chapter.reordered", "book", book.uuid)
          Events.book_changed(book.uuid)
          {:noreply, load_chapters(socket)}

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, Errors.message(reason)) |> load_chapters()}
      end
    end)
  end

  def handle_event("trash_chapter", %{"uuid" => uuid}, socket) do
    with_chapter(socket, uuid, [], fn book, chapter ->
      case Chapters.trash_chapter(scope(socket), book, chapter) do
        {:ok, trashed} ->
          Activity.log(socket, "chapter.trashed", "chapter", trashed.uuid, %{book_uuid: book.uuid})

          Events.book_changed(book.uuid)

          {:noreply,
           socket
           |> put_flash(
             :info,
             gettext("“%{title}” was moved to the trash.", title: trashed.title)
           )
           |> load_chapters()}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, Errors.message(reason))}
      end
    end)
  end

  def handle_event("restore_chapter", %{"uuid" => uuid}, socket) do
    with_chapter(socket, uuid, [include_trashed: true], fn book, chapter ->
      case Chapters.restore_chapter(scope(socket), book, chapter) do
        {:ok, restored} ->
          Activity.log(socket, "chapter.restored", "chapter", restored.uuid, %{
            book_uuid: book.uuid
          })

          Events.book_changed(book.uuid)

          {:noreply, load_chapters(socket)}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, Errors.message(reason))}
      end
    end)
  end

  # ── Helpers ────────────────────────────────────────────────────────

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  defp new_chapter_form, do: to_form(Chapters.change_chapter(%Chapter{}))

  # Its own id prefix: the "new chapter" form on the same page is also a
  # `chapter` form, and two inputs may not share an id.
  defp rename_form(changeset), do: to_form(changeset, id: "rename-chapter")

  defp subscribe(socket, book) do
    if connected?(socket) and socket.assigns.subscribed != book.uuid do
      Events.subscribe(book.uuid)
      assign(socket, :subscribed, book.uuid)
    else
      socket
    end
  end

  defp put_book(socket, book) do
    assign(socket, book: book, page_title: Book.title_in(book, socket.assigns.viewing))
  end

  defp load_chapters(socket) do
    book = socket.assigns.book

    assign(socket,
      chapters: Chapters.list_chapters(book),
      trashed_chapters: Chapters.list_chapters(book, trashed: true)
    )
  end

  # The book as the caller may see it now, or back to the list.
  defp with_book(socket, fun) do
    case Books.fetch_book(scope(socket), socket.assigns.book.uuid) do
      {:ok, book} -> fun.(book)
      {:error, :not_found} -> {:noreply, gone(socket)}
    end
  end

  defp with_chapter(socket, uuid, opts, fun) do
    with_book(socket, fn book ->
      case Chapters.fetch_chapter(book, uuid, opts) do
        {:ok, chapter} ->
          fun.(book, chapter)

        {:error, reason} ->
          {:noreply, socket |> put_flash(:error, Errors.message(reason)) |> load_chapters()}
      end
    end)
  end

  defp gone(socket) do
    socket
    |> put_flash(:error, gettext("That book does not exist, or you may not open it."))
    |> push_navigate(to: Paths.index())
  end

  defp move(uuids, uuid, direction) do
    case Enum.find_index(uuids, &(&1 == uuid)) do
      nil ->
        uuids

      index ->
        target = if direction == "up", do: index - 1, else: index + 1

        if target in 0..(length(uuids) - 1)//1,
          do: uuids |> List.delete_at(index) |> List.insert_at(target, uuid),
          else: uuids
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :can_write, Books.can?(assigns.book && assigns.book.role, :write))

    ~H"""
    <div :if={@book} class="flex flex-col px-4 py-6 gap-6">
      <div id="book-summary" class="flex flex-col gap-1">
        <p :if={subtitle = Book.text_in(@book, :subtitle, @viewing)} class="text-lg">
          {subtitle}
        </p>
        <p :if={(authors = authors(@book, @viewing)) != ""} class="text-base-content/80">
          {authors}
        </p>
        <div class="flex flex-wrap items-center gap-3 text-sm text-base-content/70">
          <span class="badge badge-ghost badge-sm">{@book.language}</span>
          <span>{ngettext("%{count} chapter", "%{count} chapters", length(@chapters))}</span>
          <span>{ngettext("%{count} word", "%{count} words", total_words(@chapters))}</span>
          <.link
            :if={Books.can?(@book.role, :manage)}
            id="book-properties"
            navigate={Paths.properties(@book.uuid)}
            class="btn btn-ghost btn-xs"
          >
            <.icon name="hero-adjustments-horizontal" class="w-4 h-4" /> {gettext("Properties")}
          </.link>
        </div>
      </div>

      <.empty_state
        :if={@chapters == []}
        icon="hero-document-text"
        title={gettext("No chapters yet")}
        description={gettext("Add the first chapter below.")}
      />

      <ol :if={@chapters != []} id="chapters" class="flex flex-col gap-2">
        <li
          :for={{chapter, index} <- Enum.with_index(@chapters)}
          id={"chapter-#{chapter.uuid}"}
          class="flex flex-wrap items-center gap-3 rounded-lg border border-base-300 bg-base-100 px-4 py-3"
        >
          <span class="w-6 text-right text-sm text-base-content/50">{index + 1}</span>

          <.form
            :if={@renaming == chapter.uuid}
            for={@rename_form}
            id={"rename-chapter-#{chapter.uuid}"}
            phx-submit="save_chapter_title"
            class="flex flex-1 flex-wrap items-start gap-2"
          >
            <div class="flex-1 min-w-48">
              <.input field={@rename_form[:title]} type="text" aria-label={gettext("Title")} />
            </div>
            <button type="submit" class="btn btn-primary btn-sm">{gettext("Save")}</button>
            <button type="button" phx-click="cancel_rename" class="btn btn-ghost btn-sm">
              {gettext("Cancel")}
            </button>
          </.form>

          <div :if={@renaming != chapter.uuid} class="flex-1 min-w-0">
            <.link
              navigate={Paths.chapter(@book.uuid, chapter.uuid)}
              class="font-medium truncate link-hover block"
            >
              {chapter.title}
            </.link>
            <div class="text-xs text-base-content/60">
              {ngettext("%{count} word", "%{count} words", chapter.word_count)}
              <span :if={chapter.revision > 0}>
                · {ngettext("%{count} revision", "%{count} revisions", chapter.revision)}
              </span>
            </div>
          </div>

          <div :if={@can_write and @renaming != chapter.uuid} class="flex items-center gap-1">
            <button
              type="button"
              phx-click="move_chapter"
              phx-value-uuid={chapter.uuid}
              phx-value-to="up"
              disabled={index == 0}
              class="btn btn-ghost btn-xs"
              aria-label={gettext("Move up")}
              title={gettext("Move up")}
            >
              <.icon name="hero-arrow-up" class="w-4 h-4" />
            </button>
            <button
              type="button"
              phx-click="move_chapter"
              phx-value-uuid={chapter.uuid}
              phx-value-to="down"
              disabled={index == length(@chapters) - 1}
              class="btn btn-ghost btn-xs"
              aria-label={gettext("Move down")}
              title={gettext("Move down")}
            >
              <.icon name="hero-arrow-down" class="w-4 h-4" />
            </button>
            <button
              type="button"
              phx-click="rename_chapter"
              phx-value-uuid={chapter.uuid}
              class="btn btn-ghost btn-xs"
              aria-label={gettext("Rename")}
              title={gettext("Rename")}
            >
              <.icon name="hero-pencil" class="w-4 h-4" />
            </button>
            <button
              type="button"
              phx-click="trash_chapter"
              phx-value-uuid={chapter.uuid}
              data-confirm={
                gettext("Move “%{title}” to the trash? You can restore it later.",
                  title: chapter.title
                )
              }
              class="btn btn-ghost btn-xs text-error"
              aria-label={gettext("Move to trash")}
              title={gettext("Move to trash")}
            >
              <.icon name="hero-trash" class="w-4 h-4" />
            </button>
          </div>
        </li>
      </ol>

      <.form
        :if={@can_write}
        for={@chapter_form}
        id="new-chapter-form"
        phx-change="validate_chapter"
        phx-submit="add_chapter"
        class="flex flex-wrap items-start gap-2"
      >
        <div class="flex-1 min-w-48">
          <.input
            field={@chapter_form[:title]}
            type="text"
            placeholder={gettext("Title of the new chapter")}
            aria-label={gettext("Title of the new chapter")}
          />
        </div>
        <button type="submit" class="btn btn-primary btn-sm">
          <.icon name="hero-plus" class="w-4 h-4" /> {gettext("Add chapter")}
        </button>
      </.form>

      <section :if={@trashed_chapters != []} id="trashed-chapters" class="flex flex-col gap-2">
        <h2 class="text-sm font-medium text-base-content/70">{gettext("Trashed chapters")}</h2>
        <ul class="flex flex-col gap-2">
          <li
            :for={chapter <- @trashed_chapters}
            id={"trashed-chapter-#{chapter.uuid}"}
            class="flex items-center gap-3 rounded-lg border border-dashed border-base-300 px-4 py-2"
          >
            <span class="flex-1 min-w-0 truncate text-base-content/70">{chapter.title}</span>
            <button
              :if={@can_write}
              type="button"
              phx-click="restore_chapter"
              phx-value-uuid={chapter.uuid}
              class="btn btn-ghost btn-xs"
            >
              <.icon name="hero-arrow-uturn-left" class="w-4 h-4" /> {gettext("Restore")}
            </button>
          </li>
        </ul>
      </section>
    </div>
    """
  end

  # The people printed as the book's authors, as one line.
  defp authors(book, language) do
    book
    |> Book.contributors_in(language)
    |> Enum.filter(&(&1.role == "author"))
    |> Enum.map_join(", ", & &1.name)
  end

  defp total_words(chapters), do: Enum.reduce(chapters, 0, &(&1.word_count + &2))
end
