defmodule PhoenixKitBooks.Web.BookPropertiesLive do
  @moduledoc """
  A book's properties (`/admin/books/:uuid/properties`), and the form a new
  book is made with (`/admin/books/new/properties`).

  One form in three sections: the title page (title, subtitle, contributors,
  series, edition, year, the book's primary language), the copyright page
  (publisher, copyright, rights, credits) and discovery (description,
  keywords, subjects, audience). All three are always in the page, with two
  hidden, so one Save sends every field.

  On a site with more than one language the texts sit under core's language
  tabs; see `PhoenixKitBooks.Schemas.Book` for where each language is kept.

  The contributors being edited are an assign of their own, the list as the
  form shows it, blank rows included. It is merged with what the form sends
  and handed to the changeset, which drops the rows nobody filled in.

  Save and Cancel go back to where the person came from: the books list when
  the link said so (`Paths.properties(uuid, from: :list)`), the book page
  otherwise.

  Only an owner changes a book's properties (`Books.update_book/3`); anyone
  else is sent to the book page.
  """

  use PhoenixKitWeb, :live_view
  use Gettext, backend: PhoenixKitBooks.Gettext

  import PhoenixKitWeb.Components.MultilangForm

  alias PhoenixKit.Modules.Languages
  alias PhoenixKitBooks.{Books, Errors, Events, Paths}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Web.{Activity, BookForm}

  @sections ~w(title copyright discovery)

  # Which section shows a field, so a refused save opens on the first error.
  @copyright_fields ~w(publisher publisher_place copyright_holder copyright_year rights credits)a
  @discovery_fields ~w(description keywords subjects audience)a

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> mount_multilang(open_on: :primary)
     |> assign(
       page_title: gettext("Book properties"),
       page_section: gettext("Books"),
       page_section_path: Paths.index(),
       page_crumbs: [],
       book: nil,
       new?: false,
       changeset: nil,
       form: nil,
       contributors: [],
       section: "title",
       from_list?: false
     )}
  end

  @impl true
  def handle_params(%{"uuid" => "new"}, _uri, socket) do
    if Books.user_uuid(scope(socket)) do
      book = %Book{language: socket.assigns.primary_language || "en"}

      {:noreply,
       socket
       |> assign(book: book, new?: true, page_title: gettext("New book"), contributors: [])
       |> assign_changeset(Books.change_book(book))}
    else
      {:noreply, socket |> put_flash(:error, Errors.message(:unauthorized)) |> to_index()}
    end
  end

  def handle_params(%{"uuid" => uuid} = params, _uri, socket) do
    section = if params["section"] in @sections, do: params["section"], else: "title"
    socket = assign(socket, from_list?: params["from"] == "list", section: section)

    case Books.fetch_book(scope(socket), uuid) do
      {:ok, book} ->
        if Books.can?(book.role, :manage),
          do: {:noreply, edit(socket, book)},
          else: {:noreply, refuse(socket, book)}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> put_flash(:error, gettext("That book does not exist, or you may not open it."))
         |> to_index()}
    end
  end

  # ── Events ─────────────────────────────────────────────────────────

  @impl true
  def handle_event("section", %{"to" => section}, socket) when section in @sections do
    {:noreply, assign(socket, :section, section)}
  end

  # Core's multilang hook answers this first on the cores that have it.
  def handle_event("switch_language", %{"lang" => lang}, socket) do
    {:noreply, handle_switch_language(socket, lang)}
  end

  def handle_event("validate", %{"book" => params}, socket) do
    {socket, params} = prepare(socket, params)
    changeset = socket.assigns.book |> Books.change_book(params) |> Map.put(:action, :validate)
    {:noreply, assign_changeset(socket, changeset)}
  end

  def handle_event("save", %{"book" => params}, socket) do
    {socket, params} = prepare(socket, params)

    if socket.assigns.new?,
      do: {:noreply, create(socket, params)},
      else: {:noreply, update(socket, params)}
  end

  def handle_event(
        "search_languages",
        %{"q" => query, "limit" => limit},
        %{assigns: %{changeset: %Ecto.Changeset{} = changeset}} = socket
      )
      when is_binary(query) and is_integer(limit) do
    excluded = [Ecto.Changeset.get_field(changeset, :language) | translation_targets(changeset)]
    excluded = Enum.map(excluded, &String.downcase(&1 || ""))
    term = query |> String.trim() |> String.downcase()

    matches =
      Languages.get_available_languages()
      |> Enum.reject(&(String.downcase(&1.code) in excluded))
      |> Enum.filter(fn lang ->
        Enum.any?(
          [lang.name, lang.native, lang.code],
          &String.contains?(String.downcase(&1 || ""), term)
        )
      end)

    results =
      matches
      |> Enum.take(max(limit, 1))
      |> Enum.map(fn lang ->
        %{
          kind: "language",
          uuid: lang.code,
          label: lang.name,
          sublabel: lang.code,
          icon: "hero-language"
        }
      end)

    {:noreply,
     push_event(socket, "language_results", %{
       q: query,
       results: results,
       has_more: length(matches) > length(results)
     })}
  end

  def handle_event(
        "add_language",
        %{"uuid" => code},
        %{assigns: %{changeset: %Ecto.Changeset{} = changeset}} = socket
      )
      when is_binary(code) do
    targets = translation_targets(changeset)

    socket =
      if Languages.get_available_language_by_code(code),
        do: put_targets(socket, targets ++ [code]),
        else: socket

    {:noreply, push_event(socket, "language_added", %{})}
  end

  def handle_event(
        "remove_language",
        %{"code" => code},
        %{assigns: %{changeset: %Ecto.Changeset{} = changeset}} = socket
      )
      when is_binary(code) do
    {:noreply, put_targets(socket, List.delete(translation_targets(changeset), code))}
  end

  def handle_event("add_contributor", _params, socket) do
    row = %{"role" => "author", "name" => "", "names" => %{}}
    {:noreply, put_contributors(socket, socket.assigns.contributors ++ [row])}
  end

  def handle_event("remove_contributor", %{"index" => index}, socket) do
    case Integer.parse(index) do
      {index, ""} when index >= 0 ->
        {:noreply, put_contributors(socket, List.delete_at(socket.assigns.contributors, index))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("move_contributor", %{"index" => index, "to" => direction}, socket)
      when direction in ["up", "down"] do
    contributors = socket.assigns.contributors

    with {index, ""} <- Integer.parse(index),
         target = if(direction == "up", do: index - 1, else: index + 1),
         true <- index in 0..(length(contributors) - 1)//1,
         true <- target in 0..(length(contributors) - 1)//1 do
      {person, rest} = List.pop_at(contributors, index)
      {:noreply, put_contributors(socket, List.insert_at(rest, target, person))}
    else
      _ -> {:noreply, socket}
    end
  end

  # The language tab switch is debounced through this message. Core's
  # multilang hook answers it first on the cores that have the hook.
  @impl true
  def handle_info({:__multilang_apply_lang__, lang}, socket) do
    {:noreply, handle_multilang_apply_lang(socket, lang)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # ── Saving ─────────────────────────────────────────────────────────

  defp create(socket, params) do
    case Books.create_book(scope(socket), params) do
      {:ok, book} ->
        Activity.log(socket, "book.created", "book", book.uuid)
        push_navigate(socket, to: Paths.book(book.uuid))

      {:error, %Ecto.Changeset{} = changeset} ->
        failed(socket, Map.put(changeset, :action, :insert))

      {:error, reason} ->
        put_flash(socket, :error, Errors.message(reason))
    end
  end

  defp update(socket, params) do
    # The book as the caller may see it now: the role is checked again.
    with {:ok, book} <- Books.fetch_book(scope(socket), socket.assigns.book.uuid),
         {:ok, updated} <- Books.update_book(scope(socket), book, params) do
      Activity.log(socket, "book.updated", "book", updated.uuid)
      Events.book_changed(updated.uuid)

      # Back to where the person came from, which is where they see the result.
      socket
      |> put_flash(:info, gettext("The book's properties were saved."))
      |> push_navigate(to: back_path(socket.assigns))
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        failed(socket, Map.put(changeset, :action, :update))

      {:error, :not_found} ->
        socket |> put_flash(:error, Errors.message(:not_found)) |> to_index()

      {:error, reason} ->
        put_flash(socket, :error, Errors.message(reason))
    end
  end

  # Open the section holding the first field that was refused: an error in a
  # hidden section is an error nobody sees.
  defp failed(socket, changeset) do
    fields = Keyword.keys(changeset.errors)

    section =
      cond do
        fields == [] -> socket.assigns.section
        Enum.any?(fields, &(&1 not in (@copyright_fields ++ @discovery_fields))) -> "title"
        Enum.any?(fields, &(&1 in @copyright_fields)) -> "copyright"
        true -> "discovery"
      end

    socket
    |> assign(:section, section)
    |> assign_changeset(changeset)
    |> put_flash(:error, Errors.message(changeset))
  end

  # ── Helpers ────────────────────────────────────────────────────────

  defp scope(socket), do: socket.assigns[:phoenix_kit_current_scope]

  defp to_index(socket), do: push_navigate(socket, to: Paths.index())

  # The page Save and Cancel return to.
  defp back_path(%{new?: true}), do: Paths.index()
  defp back_path(%{from_list?: true}), do: Paths.index()
  defp back_path(%{book: book}), do: Paths.book(book.uuid)

  defp refuse(socket, book) do
    socket
    |> put_flash(:error, gettext("Only the book's owner can change its properties."))
    |> push_navigate(to: Paths.book(book.uuid))
  end

  defp edit(socket, book) do
    title = Book.title_in(book, BookForm.viewing_language())

    socket
    |> assign(
      book: book,
      new?: false,
      page_title: gettext("Properties"),
      page_crumbs: [%{label: title, path: Paths.book(book.uuid)}],
      contributors: book.contributors || []
    )
    |> assign_changeset(Books.change_book(book))
  end

  defp assign_changeset(socket, changeset) do
    assign(socket, changeset: changeset, form: to_form(changeset))
  end

  # What the form sent, with each text and each contributor's name put where
  # the language tab in view says it belongs.
  defp prepare(socket, params) do
    %{contributors: contributors, current_lang: lang, changeset: changeset} = socket.assigns

    contributors =
      BookForm.merge_contributors(
        contributors,
        params["contributors"],
        lang,
        BookForm.primary_tab?(socket.assigns)
      )

    params =
      params
      |> Map.delete("contributors")
      |> BookForm.params(socket, changeset)
      |> Map.put("contributors", contributors)

    {assign(socket, :contributors, contributors), params}
  end

  defp translation_targets(changeset),
    do: Ecto.Changeset.get_field(changeset, :translation_languages, [])

  defp put_targets(socket, targets) do
    changeset = socket.assigns.changeset
    params = Map.put(changeset.params || %{}, "translation_languages", targets)
    updated = Books.change_book(socket.assigns.book, params)
    assign_changeset(socket, %{updated | action: changeset.action})
  end

  # A row added, removed or moved: nothing was typed, so the changeset in
  # hand keeps everything else and only its contributors are replaced.
  defp put_contributors(socket, contributors) do
    changeset =
      socket.assigns.book
      |> Books.change_book(
        Map.put(socket.assigns.changeset.params || %{}, "contributors", contributors)
      )
      |> Map.put(:action, socket.assigns.changeset.action)

    socket |> assign(:contributors, contributors) |> assign_changeset(changeset)
  end

  @doc "The translated name of a contributor's role."
  @spec role_label(String.t() | nil) :: String.t()
  def role_label("author"), do: gettext("Author")
  def role_label("editor"), do: gettext("Editor")
  def role_label("translator"), do: gettext("Translator")
  def role_label("illustrator"), do: gettext("Illustrator")
  def role_label("photographer"), do: gettext("Photographer")
  def role_label("foreword"), do: gettext("Foreword by")
  def role_label("afterword"), do: gettext("Afterword by")
  def role_label("contributor"), do: gettext("Contributor")
  def role_label(_role), do: ""

  defp role_options, do: Enum.map(Book.contributor_roles(), &{role_label(&1), &1})

  defp language_options(tabs, current) do
    options = Enum.map(tabs, &{&1.name, &1.code})

    # The book's own language when the site no longer has it: a select that
    # cannot show the stored value would silently change it.
    if is_binary(current) and current != "" and not Enum.any?(tabs, &(&1.code == current)),
      do: options ++ [{current, current}],
      else: options
  end

  # ── Template ───────────────────────────────────────────────────────

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:primary?, BookForm.primary_tab?(assigns))
      |> assign(
        :lang_data,
        get_lang_data(assigns.changeset, assigns.current_lang, assigns.multilang_enabled)
      )

    ~H"""
    <div :if={@form && @changeset} class="flex flex-col px-4 py-6 gap-6">
      <.form for={@form} id="book-properties-form" phx-change="validate" phx-submit="save">
        <div class="card bg-base-100 border border-base-300">
          <div class="card-body gap-4">
            <.multilang_tabs
              multilang_enabled={@multilang_enabled}
              language_tabs={@language_tabs}
              current_lang={@current_lang || ""}
              class="pb-0"
            />

            <div role="tablist" class="tabs tabs-border">
              <button
                :for={{id, label} <- sections()}
                type="button"
                role="tab"
                id={"section-tab-#{id}"}
                aria-selected={to_string(@section == id)}
                phx-click="section"
                phx-value-to={id}
                class={["tab", @section == id && "tab-active"]}
              >
                {label}
              </button>
            </div>

            <.multilang_fields_wrapper
              multilang_enabled={@multilang_enabled}
              current_lang={@current_lang || ""}
              skeleton_class="pt-2"
            >
              <div id="section-title" class={["flex flex-col gap-4", @section != "title" && "hidden"]}>
                <.text field="title" label={gettext("Title")} required {text_assigns(assigns)} />
                <.text field="subtitle" label={gettext("Subtitle")} {text_assigns(assigns)} />

                <.contributors contributors={@contributors} primary?={@primary?} lang={@current_lang} />

                <div class="grid gap-4 sm:grid-cols-[1fr_10rem]">
                  <.text
                    field="series"
                    label={gettext("Series")}
                    hint={gettext("Leave empty when the book is not part of a series.")}
                    {text_assigns(assigns)}
                  />
                  <.input
                    field={@form[:series_number]}
                    type="text"
                    label={gettext("Number in series")}
                  />
                </div>

                <div class="grid gap-4 sm:grid-cols-[1fr_10rem]">
                  <.text
                    field="edition"
                    label={gettext("Edition")}
                    placeholder={gettext("Second edition, revised")}
                    hint={
                      gettext(
                        "Optional. Leave empty for a first edition: nothing is printed until there is a second one."
                      )
                    }
                    {text_assigns(assigns)}
                  />
                  <.input
                    field={@form[:published_year]}
                    type="number"
                    label={gettext("Year published")}
                  />
                </div>

                <div class="max-w-xs">
                  <.select
                    :if={@multilang_enabled}
                    field={@form[:language]}
                    label={gettext("Primary language")}
                    options={language_options(@language_tabs, @form[:language].value)}
                  />
                  <.input
                    :if={!@multilang_enabled}
                    field={@form[:language]}
                    type="text"
                    label={gettext("Primary language (code)")}
                    required
                  />
                  <p class="mt-1 text-sm text-base-content/60">
                    {gettext("The language the book is written in. Translations are made from it.")}
                  </p>
                </div>

                <div class="max-w-sm">
                  <label for="book_translation_languages" class="label">
                    {gettext("Translation languages")}
                  </label>
                  <input type="hidden" name="book[translation_languages][]" value="" />
                  <ul
                    id="selected-translation-languages"
                    class="mb-2 flex flex-wrap gap-2 empty:hidden"
                  >
                    <li
                      :for={code <- translation_targets(@changeset)}
                      class="inline-flex items-center gap-1 rounded-md bg-base-200 px-2 py-1"
                    >
                      <% language = Languages.get_available_language_by_code(code) %>
                      <% name = if language, do: language.name, else: code %>
                      <input type="hidden" name="book[translation_languages][]" value={code} />
                      {name}
                      <button
                        type="button"
                        phx-click="remove_language"
                        phx-value-code={code}
                        class="btn btn-ghost btn-xs btn-circle"
                        aria-label={gettext("Remove %{language}", language: name)}
                      >
                        <span class="hero-x-mark size-4" aria-hidden="true"></span>
                      </button>
                    </li>
                  </ul>
                  <PhoenixKitWeb.Components.Core.SearchPicker.search_picker
                    id="book_translation_languages"
                    dropdown_id="translation-language-options"
                    search_event="search_languages"
                    results_event="language_results"
                    pick_event="add_language"
                    staged_event="language_added"
                    search_on_focus
                    close_on_pick
                    placeholder={gettext("Search languages")}
                    searching_label={gettext("Searching…")}
                    no_matches_label={gettext("No matching languages")}
                    more_label={gettext("Load more")}
                    loading_more_label={gettext("Loading…")}
                    adding_label={gettext("Adding…")}
                    aria-describedby="book-translation-help"
                  />
                  <p id="book-translation-help" class="mt-1 text-sm text-base-content/60">
                    {gettext("Choose the languages you plan to translate this book into.")}
                    {gettext("Leave empty for a single-language book.")}
                  </p>
                </div>
              </div>

              <div
                id="section-copyright"
                class={["flex flex-col gap-4", @section != "copyright" && "hidden"]}
              >
                <div class="grid gap-4 sm:grid-cols-2">
                  <.text field="publisher" label={gettext("Publisher")} {text_assigns(assigns)} />
                  <.text
                    field="publisher_place"
                    label={gettext("Place of publication")}
                    {text_assigns(assigns)}
                  />
                </div>
                <div class="grid gap-4 sm:grid-cols-[1fr_10rem]">
                  <.text
                    field="copyright_holder"
                    label={gettext("Copyright holder")}
                    hint={gettext("Usually the author. Printed as © year holder.")}
                    {text_assigns(assigns)}
                  />
                  <.input
                    field={@form[:copyright_year]}
                    type="number"
                    label={gettext("Copyright year")}
                  />
                </div>
                <.text
                  field="rights"
                  type="textarea"
                  label={gettext("Rights statement")}
                  placeholder={gettext("All rights reserved.")}
                  hint={gettext("Or the licence the book is published under.")}
                  {text_assigns(assigns)}
                />
                <.text
                  field="credits"
                  type="textarea"
                  label={gettext("Credits")}
                  hint={
                    gettext("Cover design, typesetting, printing and other credits, one per line.")
                  }
                  {text_assigns(assigns)}
                />
                <p class="text-sm text-base-content/60">
                  {gettext(
                    "ISBNs are not here: each format of the book has its own, and they are entered with the formats."
                  )}
                </p>
              </div>

              <div
                id="section-discovery"
                class={["flex flex-col gap-4", @section != "discovery" && "hidden"]}
              >
                <.text
                  field="description"
                  type="textarea"
                  rows={6}
                  label={gettext("Description")}
                  hint={
                    gettext(
                      "The text a reader sees before opening the book: the back cover, a catalogue, a shop."
                    )
                  }
                  {text_assigns(assigns)}
                />
                <.text
                  field="keywords"
                  label={gettext("Keywords")}
                  hint={gettext("Separated by commas.")}
                  {text_assigns(assigns)}
                />
                <.input
                  field={@form[:subjects]}
                  type="text"
                  label={gettext("Subject codes")}
                />
                <p class="-mt-3 text-sm text-base-content/60">
                  {gettext("BISAC or Thema codes, separated by commas. The same in every language.")}
                </p>
                <.text
                  field="audience"
                  label={gettext("Intended audience")}
                  placeholder={gettext("General readers")}
                  {text_assigns(assigns)}
                />
              </div>
            </.multilang_fields_wrapper>

            <div class="flex gap-2">
              <button type="submit" class="btn btn-primary btn-sm">
                {if @new?, do: gettext("Create book"), else: gettext("Save")}
              </button>
              <.link id="cancel-properties" navigate={back_path(assigns)} class="btn btn-ghost btn-sm">
                {gettext("Cancel")}
              </.link>
            </div>
          </div>
        </div>
      </.form>
    </div>
    """
  end

  defp sections do
    [
      {"title", gettext("Title page")},
      {"copyright", gettext("Copyright page")},
      {"discovery", gettext("Discovery")}
    ]
  end

  # What every translatable text needs from the page.
  defp text_assigns(assigns) do
    Map.take(assigns, [
      :changeset,
      :multilang_enabled,
      :current_lang,
      :primary_language,
      :lang_data
    ])
  end

  attr(:field, :string, required: true)
  attr(:label, :string, required: true)
  attr(:type, :string, default: "input")
  attr(:rows, :integer, default: 3)
  attr(:required, :boolean, default: false)
  attr(:placeholder, :string, default: nil)
  attr(:hint, :string, default: nil)
  attr(:changeset, :any, required: true)
  attr(:multilang_enabled, :boolean, required: true)
  attr(:current_lang, :string, default: nil)
  attr(:primary_language, :string, default: nil)
  attr(:lang_data, :map, required: true)

  # One translatable text of the book.
  defp text(assigns) do
    ~H"""
    <.translatable_field
      field_name={@field}
      form_prefix="book"
      changeset={@changeset}
      schema_field={String.to_existing_atom(@field)}
      multilang_enabled={@multilang_enabled}
      current_lang={@current_lang || ""}
      primary_language={@primary_language || ""}
      lang_data={@lang_data}
      label={@label}
      type={@type}
      rows={@rows}
      required={@required}
      placeholder={@placeholder}
      hint={@hint}
      class="w-full"
    />
    """
  end

  attr(:contributors, :list, required: true)
  attr(:primary?, :boolean, required: true)
  attr(:lang, :string, default: nil)

  defp contributors(assigns) do
    ~H"""
    <fieldset id="contributors" class="flex flex-col gap-2">
      <legend class="text-sm font-medium mb-1">{gettext("Authors and contributors")}</legend>
      <p :if={!@primary?} class="text-sm text-base-content/60">
        {gettext(
          "Write each name as it is written in this language. An empty name uses the main one."
        )}
      </p>

      <div
        :for={{person, index} <- Enum.with_index(@contributors)}
        id={"contributor-#{index}"}
        class="flex flex-wrap items-center gap-2"
      >
        <%= if @primary? do %>
          <select
            name={"book[contributors][#{index}][role]"}
            id={"contributor-#{index}-role"}
            aria-label={gettext("Role")}
            class="select select-sm w-40"
          >
            {Phoenix.HTML.Form.options_for_select(role_options(), person["role"])}
          </select>
          <input
            type="text"
            name={"book[contributors][#{index}][name]"}
            id={"contributor-#{index}-name"}
            value={person["name"]}
            placeholder={gettext("Name as printed")}
            aria-label={gettext("Name as printed")}
            maxlength="300"
            class="input input-sm flex-1 min-w-48"
          />
          <button
            type="button"
            phx-click="move_contributor"
            phx-value-index={index}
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
            phx-click="move_contributor"
            phx-value-index={index}
            phx-value-to="down"
            disabled={index == length(@contributors) - 1}
            class="btn btn-ghost btn-xs"
            aria-label={gettext("Move down")}
            title={gettext("Move down")}
          >
            <.icon name="hero-arrow-down" class="w-4 h-4" />
          </button>
          <button
            type="button"
            phx-click="remove_contributor"
            phx-value-index={index}
            class="btn btn-ghost btn-xs text-error"
            aria-label={gettext("Remove")}
            title={gettext("Remove")}
          >
            <.icon name="hero-x-mark" class="w-4 h-4" />
          </button>
        <% else %>
          <span class="w-40 text-sm text-base-content/70">{role_label(person["role"])}</span>
          <input
            type="text"
            name={"book[contributors][#{index}][name_in]"}
            id={"contributor-#{index}-name-in"}
            value={Book.name_in(person, @lang)}
            placeholder={person["name"]}
            aria-label={gettext("Name in this language")}
            maxlength="300"
            class="input input-sm flex-1 min-w-48"
          />
        <% end %>
      </div>

      <div :if={@primary?}>
        <button type="button" id="add-contributor" phx-click="add_contributor" class="btn btn-sm">
          <.icon name="hero-plus" class="w-4 h-4" /> {gettext("Add a person")}
        </button>
      </div>
      <p :if={!@primary? and @contributors == []} class="text-sm text-base-content/60">
        {gettext("Add people on the main language's tab first.")}
      </p>
    </fieldset>
    """
  end
end
