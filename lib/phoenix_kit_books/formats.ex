defmodule PhoenixKitBooks.Formats do
  @moduledoc """
  The outputs a book is made in, and the unit system its lengths are shown in.

  A book has any number of PDF formats, one for each page size it is printed
  or laid out in, and at most one EPUB and one web edition, which reflow and
  have no page. A format belongs to the book, not to a revision of its text.

  Each kind keeps its options in the format's `settings` map; `settings/1`
  reads them over the kind's defaults, so an option added later needs no
  migration and an old row answers with the default. Lengths are whole
  micrometres (`PhoenixKitBooks.Units`).

  Everyone who may open the book may read its formats; only its owner
  changes them or the unit system.
  """
  import Ecto.Query

  alias PhoenixKitBooks.{Books, Units}
  alias PhoenixKitBooks.Schemas.{Book, Format}

  @kinds ~w(pdf epub web)
  @max_formats 30
  @max_name 80

  # Portrait, in micrometres.
  @sizes [
    {"a4", {210_000, 297_000}},
    {"a5", {148_000, 210_000}},
    {"a6", {105_000, 148_000}},
    {"b5", {176_000, 250_000}},
    {"letter", {215_900, 279_400}},
    {"legal", {215_900, 355_600}},
    {"half_letter", {139_700, 215_900}},
    {"trade", {152_400, 228_600}},
    {"pocket", {127_000, 203_200}}
  ]
  @size_keys Enum.map(@sizes, &elem(&1, 0)) ++ ["custom"]
  @page_range 20_000..2_000_000
  @max_margin 500_000
  @max_bleed 50_000

  @margins ~w(margin_inside margin_outside margin_top margin_bottom)
  @bleeds ~w(bleed_inside bleed_outside bleed_top bleed_bottom)

  @choices %{
    "pdf" => %{
      "printer" => ~w(none kdp),
      "paper" => ~w(white cream color color_premium)
    },
    "epub" => %{
      "toc_depth" => ~w(1 2 3),
      "images" => ~w(original 2560 1600 1200),
      "align" => ~w(justify left)
    },
    "web" => %{
      "pages" => ~w(chapter single),
      "width" => ~w(narrow medium wide),
      "theme" => ~w(auto light dark)
    }
  }
  @switches %{
    "epub" => ~w(embed_fonts hyphenate),
    "web" => ~w(reader_controls interactive)
  }

  @type scope :: Books.scope()
  @type error ::
          :not_found
          | :unauthorized
          | :format_exists
          | :format_limit
          | {:format_fields, [String.t()]}

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # ── Reading ────────────────────────────────────────────────────────

  @doc "The kinds of format, in the order they are offered."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc "The page sizes a PDF may take by name, each `{key, {width, height}}` in portrait."
  @spec sizes() :: [{String.t(), {pos_integer(), pos_integer()}}]
  def sizes, do: @sizes

  @doc "What a kind's option may be set to, for the options that are a choice."
  @spec choices(String.t(), String.t()) :: [String.t()]
  def choices(kind, option), do: @choices |> Map.get(kind, %{}) |> Map.get(option, [])

  @doc "The book's formats, in the order they were added."
  @spec list(Book.t()) :: [Format.t()]
  def list(%Book{uuid: uuid}) do
    repo().all(
      from(f in Format, where: f.book_uuid == ^uuid, order_by: [asc: f.position, asc: f.uuid])
    )
  end

  @doc "The unit system the book's lengths are shown and typed in."
  @spec units(Book.t()) :: Units.system()
  def units(%Book{settings: settings}), do: Units.cast((settings || %{})["units"])

  @doc """
  A kind's settings before the author changed any. A PDF starts at the page
  size and margins usual where the book's unit system is used.
  """
  @spec defaults(String.t(), Units.system()) :: map()
  def defaults("pdf", system) do
    {size, inside, outside, top, bottom} =
      if system == "us",
        do: {"trade", 19_050, 12_700, 12_700, 19_050},
        else: {"a5", 20_000, 15_000, 15_000, 20_000}

    {width, height} = size_of(size)

    %{
      "size" => size,
      "width" => width,
      "height" => height,
      "orientation" => "portrait",
      "facing" => true,
      "margins" => true,
      "print" => false,
      "printer" => "none",
      "paper" => "white",
      "margin_inside" => inside,
      "margin_outside" => outside,
      "margin_top" => top,
      "margin_bottom" => bottom,
      "bleed_inside" => 0,
      "bleed_outside" => 0,
      "bleed_top" => 0,
      "bleed_bottom" => 0
    }
  end

  def defaults("epub", _system) do
    %{
      "toc_depth" => "2",
      "images" => "2560",
      "align" => "justify",
      "embed_fonts" => true,
      "hyphenate" => true
    }
  end

  def defaults("web", _system) do
    %{
      "pages" => "chapter",
      "width" => "medium",
      "theme" => "auto",
      "reader_controls" => true,
      "interactive" => true
    }
  end

  @doc "A format's settings, every option present: the stored ones over the kind's defaults."
  @spec settings(Format.t()) :: map()
  def settings(%Format{kind: kind, settings: stored}) do
    defaults = defaults(kind, "metric")
    Map.merge(defaults, Map.take(stored || %{}, Map.keys(defaults)))
  end

  @doc """
  A PDF's page as `{width, height}` in micrometres.

  A named size is the portrait pair from `sizes/0`, turned by orientation.
  A custom size is the width and height the author typed: orientation does
  not sort those sides.
  """
  @spec page_size(map()) :: {pos_integer(), pos_integer()}
  def page_size(%{"size" => "custom", "width" => width, "height" => height})
      when is_integer(width) and is_integer(height) do
    {width, height}
  end

  def page_size(%{"size" => size, "orientation" => orientation}) do
    {a, b} = size_of(size)
    {short, long} = {min(a, b), max(a, b)}
    if orientation == "landscape", do: {long, short}, else: {short, long}
  end

  defp size_of(key) do
    {_key, size} = List.keyfind(@sizes, key, 0)
    size
  end

  @doc """
  Settings as a form shows them: lengths as text in the given unit system,
  everything else as it is stored.
  """
  @spec form(String.t(), map(), Units.system()) :: map()
  def form("pdf", settings, system) do
    Map.new(settings, fn
      {key, value} when is_integer(value) -> {key, Units.show(value, system)}
      {key, value} when is_boolean(value) -> {key, to_string(value)}
      pair -> pair
    end)
  end

  def form(_kind, settings, _system) do
    Map.new(settings, fn
      {key, value} when is_boolean(value) -> {key, to_string(value)}
      pair -> pair
    end)
  end

  # ── Writing ────────────────────────────────────────────────────────

  @doc "Sets the unit system the book's lengths are shown in. Owner only. Changes no length."
  @spec set_units(scope(), Book.t(), term()) :: {:ok, Book.t()} | {:error, error()}
  def set_units(scope, %Book{} = book, system) do
    with {:ok, book} <- owned(scope, book),
         true <- system in Units.systems(),
         {:ok, book} <- write_units(book, system) do
      {:ok, book}
    else
      false -> {:error, {:format_fields, ["units"]}}
      error -> error
    end
  end

  # `settings` is shared with the properties page. Write this one key while
  # the row is locked, so a stale copy cannot drop `translation_languages`.
  defp write_units(book, system) do
    repo().transaction(fn ->
      locked =
        repo().one(
          from(b in Book,
            where: b.uuid == ^book.uuid and is_nil(b.trashed_at),
            lock: "FOR UPDATE"
          )
        )

      if is_nil(locked) do
        repo().rollback(:not_found)
      else
        now = DateTime.utc_now()

        repo().update_all(
          from(b in Book,
            where: b.uuid == ^book.uuid,
            update: [
              set: [
                settings:
                  fragment(
                    "jsonb_set(coalesce(?, '{}'::jsonb), ARRAY['units']::text[], to_jsonb(?::text), true)",
                    b.settings,
                    ^system
                  ),
                updated_at: ^now
              ]
            ]
          ),
          []
        )

        %{
          locked
          | settings: Map.put(locked.settings || %{}, "units", system),
            updated_at: now,
            role: book.role
        }
      end
    end)
  end

  @doc """
  Adds a format of `kind` with what its form sent. Owner only. A book takes
  one EPUB and one web edition.
  """
  @spec create(scope(), Book.t(), term(), term()) :: {:ok, Format.t()} | {:error, error()}
  def create(scope, %Book{} = book, kind, params) when kind in @kinds and is_map(params) do
    repo().transaction(fn ->
      repo().query!("SELECT pg_advisory_xact_lock(hashtextextended($1::text, 0))", [
        "phoenix_kit_books:formats:" <> book.uuid
      ])

      insert_format(scope, book, kind, params)
    end)
  end

  def create(_scope, _book, _kind, _params), do: {:error, {:format_fields, ["kind"]}}

  defp insert_format(scope, book, kind, params) do
    with {:ok, book} <- owned(scope, book),
         existing = list(book),
         :ok <- room(existing, kind),
         {:ok, name, settings} <-
           cast(kind, params, "", defaults(kind, units(book)), units(book)),
         position = existing |> Enum.map(& &1.position) |> Enum.max(fn -> 0 end),
         {:ok, format} <- do_insert_format(book, kind, name, settings, position + 1) do
      touch(book)
      format
    else
      {:error, reason} -> repo().rollback(reason)
    end
  end

  defp do_insert_format(book, kind, name, settings, position) do
    %Format{book_uuid: book.uuid, kind: kind}
    |> Ecto.Changeset.change(name: name, settings: settings, position: position)
    |> Ecto.Changeset.unique_constraint(:kind, name: :books_one_reflowing_format)
    |> repo().insert()
    |> case do
      {:ok, format} -> {:ok, format}
      {:error, _changeset} -> {:error, :format_exists}
    end
  end

  @doc "Changes a format's name and settings with what its form sent. Owner only."
  @spec update(scope(), Book.t(), term(), term()) :: {:ok, Format.t()} | {:error, error()}
  def update(scope, %Book{} = book, uuid, params) when is_map(params) do
    with {:ok, book} <- owned(scope, book),
         {:ok, format} <- fetch(book, uuid),
         {:ok, name, settings} <-
           cast(format.kind, params, format.name, settings(format), units(book)),
         {:ok, updated} <-
           format |> Ecto.Changeset.change(name: name, settings: settings) |> repo().update() do
      touch(book)
      {:ok, updated}
    end
  end

  def update(_scope, _book, _uuid, _params), do: {:error, :not_found}

  @doc "Removes a format from the book. Owner only."
  @spec delete(scope(), Book.t(), term()) :: {:ok, Format.t()} | {:error, error()}
  def delete(scope, %Book{} = book, uuid) do
    with {:ok, book} <- owned(scope, book),
         {:ok, format} <- fetch(book, uuid),
         {:ok, deleted} <- repo().delete(format) do
      touch(book)
      {:ok, deleted}
    end
  end

  @doc "One of the book's formats."
  @spec fetch(Book.t(), term()) :: {:ok, Format.t()} | {:error, :not_found}
  def fetch(%Book{uuid: book_uuid}, uuid) do
    with {:ok, uuid} <- Books.cast_uuid(uuid),
         %Format{} = format <- repo().get_by(Format, uuid: uuid, book_uuid: book_uuid) do
      {:ok, format}
    else
      _ -> {:error, :not_found}
    end
  end

  # The role is read again from the database: the page's copy may be stale.
  defp owned(scope, book) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :manage) do
      {:ok, book}
    end
  end

  defp room(existing, kind) do
    cond do
      kind != "pdf" and Enum.any?(existing, &(&1.kind == kind)) -> {:error, :format_exists}
      length(existing) >= @max_formats -> {:error, :format_limit}
      true -> :ok
    end
  end

  defp touch(%Book{uuid: uuid}) do
    repo().update_all(from(b in Book, where: b.uuid == ^uuid),
      set: [updated_at: DateTime.utc_now()]
    )
  end

  # ── What a form sent ───────────────────────────────────────────────

  # A field the form did not send keeps what the format had: a section that
  # is switched off (margins, a custom size) is not in the form.
  defp cast(kind, params, current_name, current, system) do
    {settings, bad} = cast_settings(kind, params, current, system)

    {name, bad} =
      case params["name"] do
        nil ->
          {current_name || "", bad}

        name when is_binary(name) ->
          name = String.trim(name)

          if String.valid?(name) and not String.contains?(name, <<0>>) and
               String.length(name) <= @max_name,
             do: {name, bad},
             else: {"", ["name" | bad]}

        _ ->
          {"", ["name" | bad]}
      end

    if bad == [], do: {:ok, name, settings}, else: {:error, {:format_fields, Enum.uniq(bad)}}
  end

  defp cast_settings("pdf", params, current, system) do
    {settings, bad} =
      {current, []}
      |> choice(params, "size", @size_keys)
      |> choice(params, "orientation", ~w(portrait landscape))
      |> switch(params, "facing")
      |> switch(params, "margins")
      |> switch(params, "print")
      |> choice(params, "printer", @choices["pdf"]["printer"])
      |> choice(params, "paper", @choices["pdf"]["paper"])
      |> lengths(params, ~w(width height), system, @page_range)
      |> lengths(params, @margins, system, 0..@max_margin)
      |> lengths(params, @bleeds, system, 0..@max_bleed)

    settings = put_named_size(settings)
    {settings, bad ++ unfit_margins(settings)}
  end

  defp cast_settings(kind, params, current, _system) do
    acc =
      Enum.reduce(@choices[kind], {current, []}, fn {key, allowed}, acc ->
        choice(acc, params, key, allowed)
      end)

    Enum.reduce(@switches[kind], acc, &switch(&2, params, &1))
  end

  # A named size's width and height are that size's portrait sides. The form
  # does not send them, and the previous size's sides must not stay behind.
  defp put_named_size(%{"size" => size} = settings) do
    case List.keyfind(@sizes, size, 0) do
      {_key, {width, height}} -> %{settings | "width" => width, "height" => height}
      nil -> settings
    end
  end

  defp choice({settings, bad}, params, key, allowed) do
    case params[key] do
      nil ->
        {settings, bad}

      value ->
        if value in allowed,
          do: {Map.put(settings, key, value), bad},
          else: {settings, [key | bad]}
    end
  end

  defp switch({settings, bad}, params, key) do
    case params[key] do
      nil -> {settings, bad}
      value when value in ["true", "false"] -> {Map.put(settings, key, value == "true"), bad}
      _ -> {settings, [key | bad]}
    end
  end

  defp lengths(acc, params, keys, system, range) do
    Enum.reduce(keys, acc, fn key, {settings, bad} ->
      with text when not is_nil(text) <- params[key],
           {:ok, length} <- Units.parse(text, system, settings[key]),
           true <- length in range do
        {Map.put(settings, key, length), bad}
      else
        nil -> {settings, bad}
        _ -> {settings, [key | bad]}
      end
    end)
  end

  # Margins that leave no room for text on the page.
  defp unfit_margins(%{"margins" => true} = settings) do
    {width, height} = page_size(settings)

    Enum.flat_map(
      [{~w(margin_inside margin_outside), width}, {~w(margin_top margin_bottom), height}],
      fn {[a, b] = keys, room} -> if settings[a] + settings[b] >= room, do: keys, else: [] end
    )
  end

  defp unfit_margins(_settings), do: []
end
