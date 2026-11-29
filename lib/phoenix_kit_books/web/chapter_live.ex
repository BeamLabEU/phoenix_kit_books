defmodule PhoenixKitBooks.Web.ChapterLive do
  @moduledoc """
  The chapter editor (`/admin/books/:uuid/chapters/:chapter`): one Leaf
  editor and a Save control.

  Nothing is written while the author types. Leaf reports its text through
  `{:leaf_changed, …}` and this page only keeps it. Pressing Save asks Leaf
  for every pending keystroke (`:flush` with a ref) and writes when the
  answer arrives; if none arrives the last text Leaf reported is saved. The
  write itself, the role check and the revision check are
  `PhoenixKitBooks.Chapters.save_chapter/5`.

  The editor never sees block-ID markers: it is given
  `Chapters.markdown/1`, and the markers are re-attached on save.

  There is no editing lock. Two people may have one chapter open; the second
  to save is refused (`:stale`) and offered the other's version, and a save
  by somebody else is announced while the page is open.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKitBooks.{Books, Chapters, Errors, Events, Paths}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.{Activity, BookForm, CSP}

  # How long Save waits for Leaf's answer before saving what it last reported.
  @flush_timeout 3_000

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: gettext("Chapter"),
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       page_crumbs: [],
       book: nil,
       chapter: nil,
       loaded: "",
       content: "",
       dirty: false,
       pending: nil,
       conflict: nil,
       save_form: save_form(""),
       subscribed: nil
     )}
  end

  @impl true
  def handle_params(%{"uuid" => book_uuid, "chapter" => chapter_uuid}, _uri, socket) do
    with {:ok, book} <- Books.fetch_book(scope(socket), book_uuid),
         {:ok, chapter} <- Chapters.fetch_chapter(book, chapter_uuid) do
      {:noreply, socket |> subscribe(book) |> put_book(book) |> load(chapter)}
    else
      {:error, :not_found} -> {:noreply, gone(socket)}
    end
  end

  # ── Events ─────────────────────────────────────────────────────────

  @impl true
  def handle_event("note_changed", %{"save" => %{"note" => note}}, socket) do
    {:noreply, assign(socket, :save_form, save_form(note))}
  end

  def handle_event("save", params, socket) do
    note = get_in(params, ["save", "note"]) || ""

    cond do
      not can_write?(socket) ->
        {:noreply, put_flash(socket, :error, Errors.message(:unauthorized))}

      socket.assigns.pending ->
        {:noreply, socket}

      true ->
        ref = Integer.to_string(System.unique_integer([:positive]))
        send_update(Leaf, id: editor_id(socket.assigns.chapter), action: :flush, ref: ref)
        Process.send_after(self(), {:flush_timeout, ref}, @flush_timeout)
        {:noreply, assign(socket, pending: %{ref: ref, note: note}, save_form: save_form(note))}
    end
  end

  def handle_event("load_latest", _params, socket) do
    %{book: book, chapter: chapter} = socket.assigns

    with {:ok, book} <- Books.fetch_book(scope(socket), book.uuid),
         {:ok, chapter} <- Chapters.fetch_chapter(book, chapter.uuid) do
      socket = socket |> put_book(book) |> load(chapter)

      # Replacing the content also resets Leaf's "unsaved changes" baseline.
      send_update(Leaf,
        id: editor_id(chapter),
        action: :set_content,
        content: socket.assigns.loaded
      )

      {:noreply, socket}
    else
      {:error, :not_found} -> {:noreply, gone(socket)}
    end
  end

  # ── Leaf ───────────────────────────────────────────────────────────

  @impl true
  def handle_info({:leaf_changed, %{markdown: markdown} = payload}, socket)
      when is_binary(markdown) do
    # Leaf debounces, so a message can arrive from an editor this page no
    # longer shows; and it reports a buffer that still matches what it loaded.
    if current_editor?(payload, socket) and Map.get(payload, :dirty, true) and
         markdown != socket.assigns.content do
      {:noreply, assign(socket, content: markdown, dirty: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(
        {:leaf_flushed, %{ref: ref, markdown: markdown}},
        %{assigns: %{pending: %{ref: ref, note: note}}} = socket
      )
      when is_binary(markdown) do
    {:noreply, save(socket, markdown, note)}
  end

  # Leaf did not answer (its script failed, or the connection dropped the
  # reply): save the last text it reported rather than leave Save hanging.
  def handle_info({:flush_timeout, ref}, %{assigns: %{pending: %{ref: ref, note: note}}} = socket) do
    {:noreply, save(socket, socket.assigns.content, note)}
  end

  def handle_info({:flush_timeout, _ref}, socket), do: {:noreply, socket}

  def handle_info({:books_chapter_saved, payload}, socket) do
    %{chapter: chapter} = socket.assigns

    if ((not Events.own?(payload) and chapter) && payload.chapter_uuid == chapter.uuid) and
         payload.revision > chapter.revision do
      {:noreply, assign(socket, :conflict, payload.revision)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:books_book_changed, _payload}, socket), do: {:noreply, socket}

  # Every other message of Leaf's (a mode switch, an answered flush that is
  # no longer awaited): nothing to do, and an unmatched message would take
  # the page down with the author's text in it.
  def handle_info({event, %{editor_id: _}}, socket) when is_atom(event), do: {:noreply, socket}

  # ── Saving ─────────────────────────────────────────────────────────

  defp save(socket, markdown, note) do
    %{book: book, chapter: chapter} = socket.assigns
    socket = assign(socket, :pending, nil)

    with {:ok, book} <- Books.fetch_book(scope(socket), book.uuid),
         {:ok, saved} <-
           Chapters.save_chapter(scope(socket), book, chapter, markdown,
             base_revision: chapter.revision,
             note: note
           ) do
      send_update(Leaf, id: editor_id(chapter), action: :mark_saved)

      socket
      |> put_book(book)
      |> assign(chapter: saved, content: markdown, dirty: false, save_form: save_form(""))
      |> saved_notice(chapter, saved)
    else
      {:error, :not_found} ->
        gone(socket)

      {:error, :stale} ->
        socket
        |> assign(:conflict, :stale)
        |> put_flash(:error, Errors.message(:stale))

      {:error, reason} ->
        put_flash(socket, :error, Errors.message(reason))
    end
  end

  defp saved_notice(socket, %{revision: revision}, %{revision: revision}) do
    put_flash(socket, :info, gettext("Nothing has changed since the last save."))
  end

  defp saved_notice(socket, _before, saved) do
    book_uuid = socket.assigns.book.uuid

    Activity.log(socket, "chapter.saved", "chapter", saved.uuid, %{
      book_uuid: book_uuid,
      revision: saved.revision
    })

    Events.chapter_saved(book_uuid, saved.uuid, saved.revision)

    put_flash(socket, :info, gettext("Saved as revision %{number}.", number: saved.revision))
  end

  # ── Helpers ────────────────────────────────────────────────────────

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  defp can_write?(socket), do: Books.can?(socket.assigns.book.role, :write)

  defp save_form(note), do: to_form(%{"note" => note}, as: :save)

  @doc """
  The Leaf editor's id for a chapter. Keyed to the chapter so a message from
  an editor that is no longer on the page can be told apart.
  """
  @spec editor_id(map()) :: String.t()
  def editor_id(%{uuid: uuid}), do: "chapter-editor-#{uuid}"

  defp current_editor?(payload, socket) do
    chapter = socket.assigns.chapter
    chapter != nil and Map.get(payload, :editor_id) == editor_id(chapter)
  end

  defp subscribe(socket, book) do
    if connected?(socket) and socket.assigns.subscribed != book.uuid do
      Events.subscribe(book.uuid)
      assign(socket, :subscribed, book.uuid)
    else
      socket
    end
  end

  defp put_book(socket, book) do
    assign(socket,
      book: book,
      page_crumbs: [
        %{label: Book.title_in(book, BookForm.viewing_language()), path: Paths.book(book.uuid)}
      ]
    )
  end

  defp load(socket, chapter) do
    markdown = Chapters.markdown(chapter)

    assign(socket,
      chapter: chapter,
      page_title: chapter.title,
      loaded: markdown,
      content: markdown,
      dirty: false,
      pending: nil,
      conflict: nil
    )
  end

  defp gone(socket) do
    socket
    |> put_flash(:error, gettext("That chapter does not exist, or you may not open it."))
    |> push_navigate(to: Paths.index())
  end

  defp save_status(%{pending: pending}) when not is_nil(pending), do: :saving
  defp save_status(%{dirty: true}), do: :unsaved
  defp save_status(_assigns), do: :saved

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :can_write, Books.can?(assigns.book && assigns.book.role, :write))

    ~H"""
    <div :if={@chapter} class="flex flex-col px-4 py-6 gap-4">
      <div :if={@conflict} id="chapter-conflict" role="alert" class="alert alert-warning">
        <.icon name="hero-exclamation-triangle" class="w-5 h-5" />
        <span>
          {gettext(
            "Someone else saved this chapter after you opened it. Loading their version replaces the text in your editor, including anything you have not saved."
          )}
        </span>
        <button type="button" phx-click="load_latest" class="btn btn-sm">
          {gettext("Load their version")}
        </button>
      </div>

      <div class="flex flex-wrap items-center justify-between gap-3">
        <div class="text-sm text-base-content/70">
          <span :if={@chapter.revision == 0}>{gettext("Not saved yet")}</span>
          <span :if={@chapter.revision > 0}>
            {gettext("Revision %{number}", number: @chapter.revision)} · {ngettext(
              "%{count} word",
              "%{count} words",
              @chapter.word_count
            )}
          </span>
          <span :if={@dirty} id="unsaved-changes" class="text-warning">
            · {gettext("Unsaved changes")}
          </span>
        </div>

        <.form
          :if={@can_write}
          for={@save_form}
          id="save-chapter-form"
          phx-change="note_changed"
          phx-submit="save"
          class="flex flex-wrap items-center gap-2"
        >
          <input
            type="text"
            name={@save_form[:note].name}
            id={@save_form[:note].id}
            value={@save_form[:note].value}
            maxlength="200"
            placeholder={gettext("Note for this version (optional)")}
            aria-label={gettext("Note for this version (optional)")}
            class="input input-sm w-64"
          />
          <button type="submit" class="btn btn-primary btn-sm" disabled={@pending != nil}>
            {gettext("Save")}
          </button>
        </.form>
      </div>

      <.live_component
        module={Leaf}
        id={editor_id(@chapter)}
        content={@loaded}
        mode={:visual}
        deny={[:html_mode]}
        placeholder={gettext("Start writing.")}
        height="70vh"
        debounce={500}
        readonly={not @can_write}
        protect_navigation={@can_write}
        save_status={save_status(assigns)}
        script_nonce={CSP.nonce(:script) || ""}
        style_nonce={CSP.nonce(:style)}
      />
    </div>
    """
  end
end
