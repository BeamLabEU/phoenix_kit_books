defmodule PhoenixKitBooks.Web.ChapterLive do
  @moduledoc """
  Chapter editor with autosaved private drafts and an explicit revision review.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKitBooks.{Blocks, Books, Chapters, Diff, Drafts, Errors, Events, Paths}
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitBooks.Web.{Activity, BookForm, CSP, WritingAppearance}

  # How long Save waits for Leaf's answer before allowing a retry.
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
       draft: nil,
       review: nil,
       dirty: false,
       pending: nil,
       conflict: nil,
       save_form: save_form(""),
       appearance: WritingAppearance.load(scope(socket)),
       appearance_open: false,
       subscribed: nil
     )}
  end

  @impl true
  def handle_params(%{"uuid" => book_uuid, "chapter" => chapter_uuid}, _uri, socket) do
    with {:ok, book} <- Books.fetch_book(scope(socket), book_uuid),
         {:ok, chapter} <- Chapters.fetch_chapter(book, chapter_uuid) do
      socket = socket |> subscribe(book) |> put_book(book)

      with :ok <- Chapter.writable(chapter),
           {:ok, draft} <- open_draft(socket, book, chapter) do
        {:noreply, load(socket, chapter, draft)}
      else
        {:error, :generated_page} when chapter.kind == "gallery" ->
          {:noreply, push_navigate(socket, to: Paths.gallery(book.uuid, chapter.uuid))}

        {:error, :generated_page} ->
          {:noreply, push_navigate(socket, to: Paths.outline_item(book.uuid, chapter.uuid))}

        {:error, _} ->
          {:noreply, gone(socket)}
      end
    else
      {:error, :not_found} -> {:noreply, gone(socket)}
    end
  end

  # ── Events ─────────────────────────────────────────────────────────

  @impl true
  def handle_event("note_changed", %{"save" => %{"note" => note}}, socket) when is_binary(note) do
    {:noreply, assign(socket, :save_form, save_form(note))}
  end

  def handle_event(
        "confirm_revision",
        %{"save" => %{"note" => note}},
        %{assigns: %{review: %{revision: revision}}} = socket
      )
      when is_binary(note) do
    %{book: book, chapter: chapter, draft: draft} = socket.assigns

    case Drafts.commit(scope(socket), book, chapter, draft, revision, note) do
      {:ok, saved} ->
        fresh = %PhoenixKitBooks.Schemas.Draft{
          chapter_uuid: saved.uuid,
          user_uuid: draft.user_uuid,
          content: draft.content,
          base_revision: saved.revision
        }

        {:noreply,
         socket
         |> assign(draft: fresh, chapter: saved, review: nil, conflict: nil)
         |> saved_notice(chapter, saved)}

      {:error, reason} ->
        {:noreply, draft_error(socket, reason)}
    end
  end

  def handle_event("confirm_revision", _, socket), do: {:noreply, socket}

  def handle_event("toggle_appearance", _, socket),
    do: {:noreply, update(socket, :appearance_open, &(!&1))}

  # The person's own setting, so nothing about the book is checked: a viewer
  # may choose how the text looks to them. The values are cast against the
  # fixed lists before anything is stored or shown.
  def handle_event("set_appearance", params, socket) do
    case WritingAppearance.save(scope(socket), Map.get(params, "appearance", %{})) do
      {:ok, appearance} -> {:noreply, assign(socket, :appearance, appearance)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, Errors.message(reason))}
    end
  end

  def handle_event("cancel_review", _, socket), do: {:noreply, assign(socket, :review, nil)}

  def handle_event(action, _params, socket) when action in ["save", "review"] do
    cond do
      not can_write?(socket) ->
        {:noreply, put_flash(socket, :error, Errors.message(:unauthorized))}

      socket.assigns.pending ->
        {:noreply, socket}

      true ->
        ref = Integer.to_string(System.unique_integer([:positive]))
        send_update(Leaf, id: editor_id(socket.assigns.chapter), action: :flush, ref: ref)
        Process.send_after(self(), {:flush_timeout, ref}, @flush_timeout)

        {:noreply,
         socket
         |> clear_flash(:error)
         |> assign(pending: %{ref: ref, action: action}, review: nil)}
    end
  end

  # ── Leaf ───────────────────────────────────────────────────────────

  @impl true
  def handle_info({:leaf_changed, %{markdown: markdown} = payload}, socket)
      when is_binary(markdown) do
    # Leaf debounces, so a message can arrive from an editor this page no
    # longer shows; and it reports a buffer that still matches what it loaded.
    if current_editor?(payload, socket) and can_write?(socket) and
         (Map.get(payload, :dirty, true) or socket.assigns.content != socket.assigns.loaded) and
         markdown != socket.assigns.content do
      {:noreply, persist(socket, markdown)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(
        {:leaf_flushed, %{ref: ref, markdown: markdown}},
        %{assigns: %{pending: %{ref: ref, action: action}}} = socket
      )
      when is_binary(markdown) do
    socket = socket |> assign(:pending, nil) |> persist(markdown)

    if action == "review" and not socket.assigns.dirty do
      {:noreply, review(socket)}
    else
      {:noreply, socket}
    end
  end

  def handle_info({:flush_timeout, ref}, %{assigns: %{pending: %{ref: ref}}} = socket) do
    {:noreply,
     socket
     |> assign(:pending, nil)
     |> put_flash(:error, gettext("The editor did not respond in time. Please try saving again."))}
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

  defp persist(socket, markdown) do
    %{book: book, chapter: chapter, draft: draft} = socket.assigns
    socket = assign(socket, content: markdown, dirty: true, review: nil)

    case Drafts.save(scope(socket), book, chapter, draft, markdown) do
      {:ok, updated} ->
        # Leaf is told which text was stored, not that "it is saved": what
        # the author typed while this ran stays unsaved in the browser, and
        # leaving the page keeps asking about it.
        send_update(Leaf, id: editor_id(chapter), action: :mark_saved, content: markdown)
        assign(socket, draft: updated, dirty: false)

      {:error, reason} ->
        draft_error(socket, reason)
    end
  end

  defp draft_error(socket, :not_found), do: gone(socket)

  defp draft_error(socket, reason),
    do: socket |> assign(:review, nil) |> put_flash(:error, Errors.message(reason))

  defp review(%{assigns: %{draft: %{uuid: nil}}} = socket),
    do: put_flash(socket, :info, gettext("Nothing has changed since the last save."))

  defp review(socket) do
    %{book: book, chapter: chapter, draft: draft} = socket.assigns

    with {:ok, book} <- Books.fetch_book(scope(socket), book.uuid),
         :ok <- Books.authorize(scope(socket), book, :write),
         {:ok, current} <- Chapters.fetch_chapter(book, chapter.uuid) do
      proposed =
        current.content |> Blocks.parse() |> Blocks.attach(draft.content) |> Blocks.dump()

      changes = Diff.chapters(current.content, proposed) |> Enum.reject(&(&1.op == :unchanged))

      if changes == [] do
        put_flash(socket, :info, gettext("Nothing has changed since the last save."))
      else
        summary =
          ngettext(
            "Changed one block in %{chapter}",
            "Changed %{count} blocks in %{chapter}",
            length(changes),
            chapter: current.title
          )

        assign(socket,
          review: %{revision: current.revision, changes: changes},
          conflict: current.revision > draft.base_revision,
          save_form: save_form(summary)
        )
      end
    else
      {:error, reason} -> draft_error(socket, reason)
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

  defp open_draft(socket, book, chapter) do
    if Books.can?(book.role, :write),
      do: Drafts.open(scope(socket), book, chapter),
      else: {:ok, nil}
  end

  defp load(socket, chapter, draft) do
    markdown = if draft, do: draft.content, else: Chapters.markdown(chapter)

    assign(socket,
      chapter: chapter,
      draft: draft,
      review: nil,
      page_title: chapter.title,
      loaded: markdown,
      content: markdown,
      dirty: false,
      pending: nil,
      conflict: draft && draft.base_revision < chapter.revision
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

  defp diff_word(%{op: :del} = assigns),
    do: ~H|<del class="bg-error/15 line-through">{@text}</del>|

  defp diff_word(%{op: :ins} = assigns),
    do: ~H|<ins class="bg-success/15 underline">{@text}</ins>|

  defp diff_word(assigns), do: ~H"{@text}"

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns, :can_write, Books.can?(assigns.book && assigns.book.role, :write))

    ~H"""
    <div :if={@chapter} class="flex flex-col px-4 py-6 gap-4">
      <div :if={@conflict} id="chapter-conflict" role="alert" class="alert alert-warning">
        <.icon name="hero-exclamation-triangle" class="w-5 h-5" />
        <span>{gettext(
          "A newer revision exists. Review changes against it before creating your revision."
        )}</span>
      </div>

      <div class="flex flex-wrap items-center gap-3">
        <span :if={@pending}>{gettext("Saving draft…")}</span>
        <span :if={@draft}>{gettext("Private draft · Based on revision %{number}",
          number: @draft.base_revision
        )}</span>
        <span :if={!@draft}>{gettext("Revision %{number}", number: @chapter.revision)}</span>
        <span :if={@draft && !@dirty && !@pending}>{gettext("All changes saved")}</span>
        <span :if={@dirty} id="unsaved-changes">{gettext("Unsaved changes")}</span>
        <button
          :if={@can_write}
          id="save-draft"
          phx-click="save"
          disabled={@pending != nil}
          class="btn btn-sm"
        >{gettext("Save draft")}</button>
        <button
          :if={@can_write}
          id="review-revision"
          phx-click="review"
          disabled={@pending != nil}
          class="btn btn-primary btn-sm"
        >{gettext("Review changes")}</button>
        <button
          id="toggle-appearance"
          type="button"
          phx-click="toggle_appearance"
          aria-expanded={to_string(@appearance_open)}
          aria-controls="appearance-form"
          class={["btn btn-ghost btn-sm ms-auto", @appearance_open && "btn-active"]}
        >
          <.icon name="hero-adjustments-horizontal" class="w-4 h-4" /> {gettext("Appearance")}
        </button>
      </div>

      <.form
        :let={f}
        :if={@appearance_open}
        for={to_form(@appearance, as: :appearance)}
        id="appearance-form"
        phx-change="set_appearance"
        phx-submit="set_appearance"
        class="flex flex-wrap items-end gap-3 rounded-lg border border-base-300 p-3"
      >
        <.select
          field={f[:font]}
          label={gettext("Font")}
          options={WritingAppearance.options("font")}
        />
        <.select
          field={f[:size]}
          label={gettext("Text size")}
          options={WritingAppearance.options("size")}
        />
        <.select
          field={f[:spacing]}
          label={gettext("Line spacing")}
          options={WritingAppearance.options("spacing")}
        />
        <.select
          field={f[:width]}
          label={gettext("Column width")}
          options={WritingAppearance.options("width")}
        />
        <button
          :if={@appearance != %{}}
          id="reset-appearance"
          type="button"
          phx-click="set_appearance"
          class="btn btn-ghost btn-sm"
        >{gettext("Reset")}</button>
      </.form>

      <.form
        :if={@review}
        for={@save_form}
        id="create-revision-form"
        phx-submit="confirm_revision"
        phx-change="note_changed"
        class="flex flex-col gap-2"
      >
        <strong>{gettext("Changes against revision %{number}", number: @review.revision)}</strong>
        <div :for={change <- @review.changes} class="min-w-0 text-sm leading-6">
          <span :if={change.moved} class="badge badge-ghost badge-sm">{gettext("Moved")}</span>
          <p :if={change.op == :edited} class="whitespace-pre-wrap break-words">
            <.diff_word :for={{op, text} <- change.words} op={op} text={text} />
          </p>
          <ins
            :if={change.op == :added}
            class="block whitespace-pre-wrap break-words border-s-2 border-success bg-success/10 px-2 underline"
          >{change.new}</ins>
          <del
            :if={change.op == :removed}
            class="block whitespace-pre-wrap break-words border-s-2 border-error bg-error/10 px-2 line-through"
          >{change.old}</del>
          <p :if={change.op == :moved} class="whitespace-pre-wrap break-words">{change.new}</p>
        </div>
        <.input field={@save_form[:note]} label={gettext("Change summary")} maxlength="300" />
        <div>
          <button class="btn btn-primary" type="submit">{gettext("Create revision")}</button>
          <button class="btn" type="button" phx-click="cancel_review">{gettext("Cancel")}</button>
        </div>
      </.form>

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
        appearance={WritingAppearance.to_leaf(@appearance)}
        script_nonce={CSP.nonce(:script) || ""}
        style_nonce={CSP.nonce(:style)}
      />
    </div>
    """
  end
end
