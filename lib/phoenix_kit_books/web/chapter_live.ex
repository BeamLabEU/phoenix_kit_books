defmodule PhoenixKitBooks.Web.ChapterLive do
  @moduledoc """
  Chapter editor with autosaved private drafts and an explicit revision review.
  """

  use PhoenixKitWeb, :live_view
  use PhoenixKitWeb.Components.MediaBrowser.Embed
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKitBooks.{Blocks, Books, Chapters, Diff, Drafts, Errors, Events, Figures}
  alias PhoenixKitBooks.{Galleries, Paths}
  alias PhoenixKitBooks.Schemas.{Book, Chapter}
  alias PhoenixKitBooks.Web.{Activity, BookForm, CSP, WritingAppearance}
  alias PhoenixKitWeb.Components.MediaBrowser

  # The figure picker's component id: its messages to this page carry it.
  @picker "figure-picker"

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
       figure: nil,
       figure_urls: %{},
       media_url: nil,
       library: nil,
       uploading: false,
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

  # ── Figures ────────────────────────────────────────────────────────

  # Closing the dialog while a file is on its way would drop the upload.
  def handle_event("figure_close", _, %{assigns: %{uploading: true}} = socket),
    do: {:noreply, socket}

  def handle_event("figure_close", _, socket), do: {:noreply, close_figure(socket)}

  def handle_event("figure_change", %{"figure" => params}, %{assigns: %{figure: %{}}} = socket) do
    case Figures.cast(socket.assigns.figure.figure, params) do
      {:ok, figure} -> {:noreply, update(socket, :figure, &%{&1 | figure: figure})}
      {:error, _} -> {:noreply, socket}
    end
  end

  def handle_event("figure_pick", _, %{assigns: %{figure: %{step: :details}}} = socket),
    do: {:noreply, update(socket, :figure, &%{&1 | step: :pick})}

  def handle_event(
        "figure_save",
        %{"figure" => params},
        %{assigns: %{figure: %{step: :details, figure: %{file: file}}}} = socket
      )
      when is_binary(file) do
    scope = scope(socket)

    with {:ok, book} <- Books.fetch_book(scope, socket.assigns.book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, figure} <- Figures.cast(socket.assigns.figure.figure, params),
         :ok <- known_file(scope, book, figure.file) do
      {:noreply, socket |> put_book(book) |> place_figure(figure) |> assign(:figure, nil)}
    else
      {:error, :not_found} -> {:noreply, gone(socket)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, Errors.message(reason))}
    end
  end

  def handle_event("figure_" <> _, _, socket), do: {:noreply, socket}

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

  # The toolbar's Figure button. With a figure selected it opens that one's
  # details; otherwise it asks which image to put where the caret is.
  def handle_info({:leaf_toolbar_action, %{id: "figure", selection: selection} = payload}, socket) do
    if current_editor?(payload, socket),
      do: {:noreply, open_figure(socket, selection)},
      else: {:noreply, socket}
  end

  # The text under a figure being placed was edited meanwhile: nothing was
  # changed, and the author is told to do it again.
  def handle_info({:leaf_bookmark, %{status: status} = payload}, socket)
      when status != :applied do
    if current_editor?(payload, socket),
      do: {:noreply, put_flash(socket, :error, Errors.message(:figure_moved))},
      else: {:noreply, socket}
  end

  def handle_info({MediaBrowser, @picker, {:picked, ids}}, socket),
    do: {:noreply, picked(socket, ids)}

  def handle_info({MediaBrowser, @picker, :pick_cancelled}, socket) do
    case socket.assigns.figure do
      %{step: :pick, figure: %{file: file}} when is_binary(file) ->
        {:noreply, socket |> stop_picker() |> update(:figure, &%{&1 | step: :details})}

      _ ->
        {:noreply, close_figure(socket)}
    end
  end

  def handle_info({MediaBrowser, @picker, {:picker_uploading, busy}}, socket),
    do: {:noreply, assign(socket, uploading: busy == true)}

  # Every other message of Leaf's (a mode switch, an answered flush that is
  # no longer awaited): nothing to do, and an unmatched message would take
  # the page down with the author's text in it.
  def handle_info({event, %{editor_id: _}}, socket) when is_atom(event), do: {:noreply, socket}

  # ── Figures ────────────────────────────────────────────────────────

  defp open_figure(socket, selection) do
    scope = scope(socket)
    selected = selection[:markdown] || ""

    with {:ok, book} <- Books.fetch_book(scope, socket.assigns.book.uuid),
         :ok <- Books.authorize(scope, book, :write),
         {:ok, library} <- Galleries.library(scope, book, create: true) do
      {figure, editing} =
        case Figures.parse(selected) do
          {:ok, figure} -> {figure, true}
          :error -> {%Figures{}, false}
        end

      socket
      |> close_figure()
      |> put_book(book)
      |> assign(
        library: library,
        uploading: false,
        figure: %{
          step: if(figure.file, do: :details, else: :pick),
          figure: figure,
          editing: editing,
          selected: selected,
          bookmark: selection[:bookmark]
        }
      )
      |> put_figure_urls(List.wrap(figure.file), refresh: true)
    else
      {:error, :not_found} -> gone(socket)
      {:error, reason} -> put_flash(socket, :error, Errors.message(reason))
    end
  end

  # What the picker answers is client input: the file must be an image in
  # this book's library before a figure may point at it.
  defp picked(%{assigns: %{figure: %{step: :pick} = state}} = socket, [id]) when is_binary(id) do
    scope = scope(socket)

    with {:ok, book} <- Books.fetch_book(scope, socket.assigns.book.uuid),
         :ok <- Books.authorize(scope, book, :write) do
      socket = socket |> put_book(book) |> stop_picker() |> put_figure_urls([id], refresh: true)

      if socket.assigns.figure_urls[id] do
        assign(socket, :figure, %{state | step: :details, figure: %{state.figure | file: id}})
      else
        socket |> close_figure() |> put_flash(:error, Errors.message(:gallery_image))
      end
    else
      {:error, :not_found} -> gone(socket)
      {:error, reason} -> socket |> close_figure() |> put_flash(:error, Errors.message(reason))
    end
  end

  defp picked(socket, _ids), do: close_figure(socket)

  # A tag the toolbar opened is client input, the same as a file the picker
  # returns: it has to be an image in this book's library.
  defp known_file(scope, book, file) do
    case Ecto.UUID.cast(file) do
      {:ok, uuid} ->
        found =
          scope
          |> Galleries.library_images(book, [uuid])
          |> Enum.any?(&(&1.uuid == uuid))

        if found, do: :ok, else: {:error, :gallery_image}

      :error ->
        {:error, :gallery_image}
    end
  end

  # The tag goes in through the bookmark Leaf made when the button was
  # pressed: over the selected figure, or at the caret as a block of its own.
  defp place_figure(socket, figure) do
    %{selected: selected, editing: editing, bookmark: bookmark} = socket.assigns.figure
    tag = Figures.build(figure)
    id = editor_id(socket.assigns.chapter)

    cond do
      is_nil(bookmark) ->
        send_update(Leaf, id: id, action: :insert_markdown, text: tag <> "\n\n")

      editing ->
        send_update(Leaf, id: id, action: :apply_bookmark, bookmark: bookmark, markdown: tag)

      true ->
        send_update(Leaf,
          id: id,
          action: :apply_bookmark,
          bookmark: bookmark,
          markdown: selected <> "\n\n" <> tag <> "\n\n"
        )
    end

    socket
  end

  defp close_figure(%{assigns: %{figure: %{bookmark: bookmark}}} = socket) do
    if bookmark do
      send_update(Leaf,
        id: editor_id(socket.assigns.chapter),
        action: :discard_bookmark,
        bookmark: bookmark
      )
    end

    socket |> stop_picker() |> assign(figure: nil)
  end

  defp close_figure(socket), do: socket

  # A browser that is no longer rendered must not be sent uploads.
  defp stop_picker(%{assigns: %{figure: %{step: :pick}}} = socket) do
    MediaBrowser.unregister_browser(@picker)
    assign(socket, uploading: false)
  end

  defp stop_picker(socket), do: socket

  # The pictures Leaf draws figures with. Only a file in this book's library
  # gets an address: a tag may name any UUID, and an address is a signed one.
  defp put_figure_urls(socket, ids, opts \\ []) do
    existing = socket.assigns.figure_urls

    missing =
      if opts[:refresh],
        do: Enum.uniq(ids),
        else: ids |> Enum.uniq() |> Enum.reject(&is_map_key(existing, &1))

    case missing do
      [] ->
        socket

      missing ->
        found =
          scope(socket)
          |> Galleries.library_images(socket.assigns.book, missing)
          |> Map.new(&{&1.uuid, &1.thumb})

        misses = Map.new(missing, &{&1, nil})
        urls = existing |> Map.merge(misses) |> Map.merge(found)

        tag = Figures.tag()

        assign(socket,
          figure_urls: urls,
          media_url: fn
            ^tag, attrs -> Map.get(urls, attrs["file"])
            _tag, _attrs -> nil
          end
        )
    end
  end

  defp place_label("inline"), do: gettext("In the text column")
  defp place_label("wide"), do: gettext("Full width of the page")
  defp place_label("page"), do: gettext("A page of its own")
  defp place_label("side"), do: gettext("Beside the text")
  defp place_label(other), do: other

  defp place_options(place) do
    Enum.map(Enum.uniq(Figures.places() ++ [place]), &{place_label(&1), &1})
  end

  defp toolbar_extra do
    [
      %{
        id: "figure",
        label: gettext("Figure"),
        title: gettext("Add an image, or edit the selected figure"),
        collapse: false
      }
    ]
  end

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

        socket
        |> assign(draft: updated, dirty: false)
        |> put_figure_urls(Figures.files(markdown))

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

  defp can_write?(%{assigns: %{book: %Book{role: role}}}), do: Books.can?(role, :write)
  defp can_write?(_socket), do: false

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
    socket =
      if socket.assigns.book && socket.assigns.book.uuid != book.uuid do
        assign(socket, figure_urls: %{}, media_url: nil, library: nil)
      else
        socket
      end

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

    socket
    |> close_figure()
    |> assign(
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
    |> put_figure_urls(Figures.files(markdown))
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
      assigns
      |> assign(:can_write, Books.can?(assigns.book && assigns.book.role, :write))
      |> assign(:picker, @picker)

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
        preserve_tags={[Figures.tag()]}
        media_url={@media_url}
        toolbar_extra={if @can_write, do: toolbar_extra(), else: []}
        appearance={WritingAppearance.to_leaf(@appearance)}
        script_nonce={CSP.nonce(:script) || ""}
        style_nonce={CSP.nonce(:style)}
      />

      <.modal
        :if={@can_write && @figure && @figure.step == :pick && @library}
        id="figure-picker-modal"
        show
        on_close="figure_close"
        max_width="7xl"
        max_height="85vh"
      >
        <:title>{gettext("Choose an image from the book's media")}</:title>
        <.live_component
          module={MediaBrowser}
          id={@picker}
          picker
          pick_mode={:single}
          only_file_type="image"
          library_uuid={@library.uuid}
          removal_guard={PhoenixKitBooks.Galleries.RemovalGuard}
          phoenix_kit_current_user={assigns[:phoenix_kit_current_user]}
          phoenix_kit_current_scope={assigns[:phoenix_kit_current_scope]}
          parent_uploads={@uploads}
        />
      </.modal>

      <.modal
        :if={@can_write && @figure && @figure.step == :details}
        id="figure-details-modal"
        show
        on_close="figure_close"
        max_width="3xl"
      >
        <:title>{if @figure.editing, do: gettext("Figure"), else: gettext("New figure")}</:title>
        <div class="mt-3 grid gap-4 sm:grid-cols-[14rem_1fr]">
          <div class="flex flex-col items-start gap-2">
            <img
              :if={url = @figure_urls[@figure.figure.file]}
              id="figure-image"
              src={url}
              alt={@figure.figure.alt}
              class="max-h-56 w-full rounded-box bg-base-200 object-contain"
            />
            <span :if={!@figure_urls[@figure.figure.file]} class="text-sm text-base-content/70">
              {gettext("Image unavailable")}
            </span>
            <button id="figure-change-image" type="button" phx-click="figure_pick" class="btn btn-sm">
              {gettext("Change image")}
            </button>
          </div>
          <.form
            for={%{}}
            as={:figure}
            id="figure-form"
            phx-change="figure_change"
            phx-submit="figure_save"
            class="grid gap-2"
          >
            <.textarea
              id="figure-caption"
              name="figure[caption]"
              label={gettext("Caption")}
              value={@figure.figure.caption}
              rows="3"
              maxlength="2000"
            />
            <.input
              type="text"
              id="figure-alt"
              name="figure[alt]"
              label={gettext("Alt text")}
              value={@figure.figure.alt}
              maxlength="2000"
            />
            <.input
              type="text"
              id="figure-credit"
              name="figure[credit]"
              label={gettext("Credit")}
              value={@figure.figure.credit}
              maxlength="2000"
            />
            <.select
              id="figure-place"
              name="figure[place]"
              label={gettext("Placement")}
              value={@figure.figure.place}
              options={place_options(@figure.figure.place)}
            />
            <div class="mt-2 flex gap-2">
              <button id="figure-save" type="submit" class="btn btn-primary btn-sm">
                {if @figure.editing, do: gettext("Save"), else: gettext("Add figure")}
              </button>
              <button type="button" phx-click="figure_close" class="btn btn-sm">
                {gettext("Cancel")}
              </button>
            </div>
          </.form>
        </div>
      </.modal>
    </div>
    """
  end
end
