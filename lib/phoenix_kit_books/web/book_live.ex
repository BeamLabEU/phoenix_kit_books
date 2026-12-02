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

  import PhoenixKitBooks.Web.BookTabs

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
       outline_generation: 0,
       selected_id: nil,
       selected: nil,
       entries: [],
       headings: %{},
       numbers: %{},
       trashed_chapters: [],
       chapter_form: nil,
       renaming: nil,
       rename_form: nil,
       subscribed: nil
     )}
  end

  @impl true
  def handle_params(%{"uuid" => uuid} = params, _uri, socket) do
    case Books.fetch_book(scope(socket), uuid) do
      {:ok, book} ->
        {:noreply,
         socket
         |> subscribe(book)
         |> put_book(book)
         |> assign(:selected_id, params["item"])
         |> load_chapters()
         |> redirect_gallery_preview()}

      {:error, :not_found} ->
        {:noreply, gone(socket)}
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
  def handle_event("new_item", _params, socket) do
    with_book(socket, fn book ->
      if Books.can?(book.role, :write) do
        {:noreply,
         socket
         |> put_book(book)
         |> assign(chapter_form: new_chapter_form(), renaming: nil, rename_form: nil)}
      else
        {:noreply, put_flash(socket, :error, Errors.message(:unauthorized))}
      end
    end)
  end

  def handle_event("cancel_new_item", _params, socket),
    do: {:noreply, assign(socket, :chapter_form, nil)}

  def handle_event(event, _params, %{assigns: %{chapter_form: nil}} = socket)
      when event in ["validate_chapter", "add_chapter"], do: {:noreply, socket}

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

          {:noreply, show_created(assign(socket, :chapter_form, nil), chapter)}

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

      %Chapter{kind: "gallery"} = item ->
        {:noreply, push_navigate(socket, to: Paths.gallery(item.book_uuid, item.uuid))}

      chapter ->
        {:noreply,
         assign(socket,
           chapter_form: nil,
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

  def handle_event("set_depth", %{"contents" => %{"depth" => depth}}, socket) do
    with_chapter(socket, socket.assigns.selected_id, [], fn book, item ->
      case item.kind == "contents" &&
             Chapters.rename_chapter(scope(socket), book, item, %{heading_depth: depth}) do
        {:ok, _} ->
          Activity.log(socket, "chapter.updated", "chapter", item.uuid, %{book_uuid: book.uuid})
          Events.book_changed(book.uuid)
          {:noreply, load_chapters(socket)}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, Errors.message(reason))}

        false ->
          {:noreply, socket}
      end
    end)
  end

  def handle_event("move_chapter", %{"uuid" => uuid, "to" => direction}, socket)
      when direction in ["up", "down"] do
    with_book(socket, fn book ->
      result = Chapters.move_chapter(scope(socket), book, uuid, direction)
      finish_reorder(socket, book, result)
    end)
  end

  def handle_event("reorder_chapters", params, socket) do
    with_book(socket, fn book ->
      result = Chapters.reorder_chapters(scope(socket), book, params["ordered_ids"])
      finish_reorder(socket, book, result)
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

  defp redirect_gallery_preview(
         %{assigns: %{selected: %Chapter{kind: "gallery"} = item}} = socket
       ),
       do: push_navigate(socket, to: Paths.gallery(item.book_uuid, item.uuid))

  defp redirect_gallery_preview(socket), do: socket

  defp show_created(socket, %Chapter{kind: "gallery"} = item),
    do: push_navigate(socket, to: Paths.gallery(item.book_uuid, item.uuid))

  defp show_created(socket, _chapter), do: load_chapters(socket)

  defp finish_reorder(socket, book, :ok) do
    Activity.log(socket, "chapter.reordered", "book", book.uuid)
    Events.book_changed(book.uuid)
    {:noreply, socket |> put_book(book) |> load_chapters()}
  end

  defp finish_reorder(socket, book, {:error, reason}) do
    # A rejected drop already moved the browser row. Remount the list even
    # when the authoritative order is identical to the last rendered order.
    {:noreply,
     socket
     |> put_book(book)
     |> load_chapters()
     |> update(:outline_generation, &(&1 + 1))
     |> put_flash(:error, Errors.message(reason))}
  end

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

    chapters = Chapters.list_chapters(book)

    selected =
      Enum.find(chapters, &(&1.uuid == socket.assigns.selected_id && Chapter.generated?(&1)))

    entries = Enum.filter(chapters, &Chapter.included?/1)

    headings =
      if selected && selected.kind == "contents",
        do: Chapters.contents_headings(book, entries, selected.heading_depth),
        else: %{}

    numbers =
      chapters
      |> Enum.filter(&(&1.kind == "chapter"))
      |> Enum.with_index(1)
      |> Map.new(fn {c, i} -> {c.uuid, i} end)

    assign(socket,
      chapters: chapters,
      selected: selected,
      entries: entries,
      headings: headings,
      numbers: numbers,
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

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :can_write, Books.can?(assigns.book && assigns.book.role, :write))

    assigns = assign(assigns, :reorderable, assigns.can_write && length(assigns.chapters) > 1)
    assigns = assign(assigns, :last_chapter, List.last(assigns.chapters))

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
          <span>{ngettext("%{count} chapter", "%{count} chapters", map_size(@numbers))}</span>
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

      <.book_tabs book={@book} active={:outline} />
      <section
        :if={@selected}
        id="outline-preview"
        class="rounded-lg border border-base-300 p-4 space-y-3"
      >
        <div class="flex items-center justify-between">
          <h3 class="font-semibold">{@selected.title}</h3>
          <.link patch={Paths.book(@book.uuid)} class="btn btn-ghost btn-sm">{gettext("Close")}</.link>
        </div>
        <%= cond do %>
          <% @selected.kind == "contents" -> %>
            <.form
              :let={f}
              :if={@can_write}
              for={to_form(%{"depth" => @selected.heading_depth}, as: :contents)}
              id="contents-settings"
              phx-change="set_depth"
              phx-submit="set_depth"
            >
              <.select
                field={f[:depth]}
                label={gettext("Include headings")}
                options={[
                  {gettext("Outline entries only"), 0}
                  | Enum.map(1..6, &{gettext("Through heading level %{level}", level: &1), &1})
                ]}
              />
            </.form>
            <p :if={@entries == []}>{gettext("No entries are included in the contents yet.")}</p>
            <ul class="space-y-1">
              <li :for={entry <- @entries}>
                <.link navigate={item_path(@book, entry)} class="link link-hover">
                  <span :if={@numbers[entry.uuid]}>{@numbers[entry.uuid]}.</span> {entry.title}
                </.link>
                <ul :if={@headings[entry.uuid] not in [nil, []]} class="ms-5 text-sm">
                  <li
                    :for={{level, text} <- @headings[entry.uuid]}
                    class={Enum.at(~w(ms-0 ms-2 ms-4 ms-6 ms-8 ms-10), level - 1)}
                  >
                    {text}
                  </li>
                </ul>
              </li>
            </ul>
          <% @selected.kind == "title_page" -> %>
            <p>{Book.title_in(@book, @viewing)}</p>
            <p>{Book.text_in(@book, :subtitle, @viewing)}</p>
            <p>{authors(@book, @viewing)}</p>
          <% true -> %>
            <p>{@book.copyright_year} {Book.text_in(@book, :copyright_holder, @viewing)}</p>
            <p>{Book.text_in(@book, :rights, @viewing)}</p>
            <p>{Book.text_in(@book, :credits, @viewing)}</p>
        <% end %>
      </section>

      <.empty_state
        :if={@chapters == []}
        icon="hero-document-text"
        title={gettext("The outline is empty")}
        description={gettext("Add the first outline item below.")}
      />

      <div :if={@chapters != []} id="chapters" role="list">
        <.draggable_list
          id={"outline-#{@reorderable}-#{@outline_generation}"}
          items={@chapters}
          item_id={& &1.uuid}
          layout={:list}
          draggable={@reorderable}
          sortable_handle=".pk-drag-handle"
          on_reorder="reorder_chapters"
        >
          <:item :let={chapter}>
            <div
              id={"chapter-#{chapter.uuid}"}
              role="listitem"
              class="flex flex-wrap items-center gap-3 rounded-lg border border-base-300 bg-base-100 px-4 py-3"
            >
              <span
                :if={@reorderable}
                class="pk-drag-handle flex size-9 items-center justify-center rounded cursor-grab touch-none text-base-content/50 hover:bg-base-200 hover:text-base-content active:cursor-grabbing"
                title={gettext("Drag to reorder")}
              >
                <.icon name="hero-bars-3" class="size-5" />
              </span>
              <span class="w-6 text-right text-sm text-base-content/50">{@numbers[chapter.uuid]}</span>

              <div class="flex-1 min-w-0">
                <.link
                  navigate={item_path(@book, chapter)}
                  class="font-medium truncate link-hover block"
                >
                  {chapter.title}
                </.link>
                <div class="text-xs text-base-content/60">
                  {Chapter.label(chapter.kind)}
                  <.chapter_counts :if={!Chapter.generated?(chapter)} chapter={chapter} />
                  <span :if={chapter.revision > 0}>
                    · {ngettext("%{count} revision", "%{count} revisions", chapter.revision)}
                  </span>
                </div>
              </div>

              <.table_row_menu
                :if={@can_write}
                id={"outline-actions-#{chapter.uuid}"}
                label={gettext("Actions for %{title}", title: chapter.title)}
                trigger_size="sm"
              >
                <.table_row_menu_link
                  :if={chapter.kind == "gallery"}
                  navigate={Paths.gallery(@book.uuid, chapter.uuid)}
                  icon="hero-pencil"
                  label={gettext("Edit gallery")}
                />
                <.table_row_menu_button
                  :if={chapter.kind != "gallery"}
                  icon="hero-pencil"
                  label={gettext("Edit outline item")}
                  phx-click="rename_chapter"
                  phx-value-uuid={chapter.uuid}
                />
                <.table_row_menu_button
                  icon="hero-arrow-up"
                  label={gettext("Move up")}
                  phx-click="move_chapter"
                  phx-value-uuid={chapter.uuid}
                  phx-value-to="up"
                  disabled={chapter.uuid == hd(@chapters).uuid}
                />
                <.table_row_menu_button
                  icon="hero-arrow-down"
                  label={gettext("Move down")}
                  phx-click="move_chapter"
                  phx-value-uuid={chapter.uuid}
                  phx-value-to="down"
                  disabled={chapter.uuid == @last_chapter.uuid}
                />
                <.table_row_menu_divider />
                <.table_row_menu_button
                  icon="hero-trash"
                  variant="error"
                  label={gettext("Move to trash")}
                  phx-click="trash_chapter"
                  phx-value-uuid={chapter.uuid}
                  data-confirm={
                    gettext("Move “%{title}” to the trash? You can restore it later.",
                      title: chapter.title
                    )
                  }
                />
              </.table_row_menu>
            </div>
          </:item>
        </.draggable_list>
      </div>

      <button
        :if={@can_write}
        id="new-outline-item"
        type="button"
        phx-click="new_item"
        class="btn btn-primary btn-sm self-start"
      >
        <.icon name="hero-plus" class="w-4 h-4" /> {gettext("Add outline item")}
      </button>

      <.item_dialog
        :if={@can_write && @chapter_form}
        form={@chapter_form}
        id="new-chapter-form"
        title={gettext("Add outline item")}
        submit_label={gettext("Add outline item")}
        on_change="validate_chapter"
        on_submit="add_chapter"
        on_close="cancel_new_item"
      />
      <.item_dialog
        :if={@can_write && @rename_form}
        form={@rename_form}
        id={"rename-chapter-#{@renaming}"}
        title={gettext("Edit outline item")}
        submit_label={gettext("Save")}
        on_change={nil}
        on_submit="save_chapter_title"
        on_close="cancel_rename"
      />

      <section :if={@trashed_chapters != []} id="trashed-chapters" class="flex flex-col gap-2">
        <h2 class="text-sm font-medium text-base-content/70">{gettext("Trashed outline items")}</h2>
        <ul class="flex flex-col gap-2">
          <li
            :for={chapter <- @trashed_chapters}
            id={"trashed-chapter-#{chapter.uuid}"}
            class="flex items-center gap-3 rounded-lg border border-dashed border-base-300 px-4 py-2"
          >
            <div class="flex-1 min-w-0">
              <div class="truncate text-base-content/70">{chapter.title}</div>
              <div :if={!Chapter.generated?(chapter)} class="text-xs text-base-content/60">
                <.chapter_counts chapter={chapter} />
              </div>
            </div>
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

  defp item_path(book, %{kind: "gallery"} = item), do: Paths.gallery(book.uuid, item.uuid)

  defp item_path(book, %{kind: kind} = item) when kind in ["title_page", "copyright_page"] do
    if Books.can?(book.role, :manage),
      do:
        Paths.property_section(
          book.uuid,
          if(kind == "title_page", do: "title", else: "copyright")
        ),
      else: Paths.outline_item(book.uuid, item.uuid)
  end

  defp item_path(book, item) do
    if Chapter.generated?(item),
      do: Paths.outline_item(book.uuid, item.uuid),
      else: Paths.chapter(book.uuid, item.uuid)
  end

  defp item_dialog(assigns) do
    ~H"""
    <.modal id={"#{@id}-dialog"} show={true} on_close={@on_close}>
      <:title>{@title}</:title>
      <.form
        for={@form}
        id={@id}
        phx-change={@on_change}
        phx-submit={@on_submit}
        class="flex flex-col gap-4"
      >
        <.input field={@form[:title]} type="text" label={gettext("Title")} autofocus />
        <.outline_fields form={@form} />
        <div class="flex justify-end gap-2">
          <button type="button" phx-click={@on_close} class="btn btn-ghost">{gettext("Cancel")}</button>
          <button type="submit" class="btn btn-primary">{@submit_label}</button>
        </div>
      </.form>
    </.modal>
    """
  end

  defp outline_fields(assigns) do
    ~H"""
    <.select
      field={@form[:kind]}
      label={gettext("Item type")}
      options={Enum.map(Chapter.editable_kinds(@form.source.data), &{Chapter.label(&1), &1})}
    />
    <.select
      :if={@form[:kind].value != "contents"}
      field={@form[:include_in_contents]}
      label={gettext("Include in table of contents")}
      options={[
        {gettext("Use type default"), ""},
        {gettext("Include"), "true"},
        {gettext("Exclude"), "false"}
      ]}
    />
    """
  end

  defp chapter_counts(assigns) do
    ~H"""
    <span>{ngettext("%{count} word", "%{count} words", @chapter.word_count)}</span>
    · <span>{ngettext("%{count} character", "%{count} characters", @chapter.character_count)}</span>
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
