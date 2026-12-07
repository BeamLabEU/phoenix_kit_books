defmodule PhoenixKitBooks.Schemas.Book do
  @moduledoc """
  A book: its title page, copyright and catalogue data, its properties and an
  ordered set of chapters.

  A book is private to its members. Whoever creates it becomes its `owner`
  (`PhoenixKitBooks.Books.create_book/2`).

  ## Texts and their translations

  Every text of the book (`translatable_fields/0`) has a column, which holds
  it in the site's main language, and may have translations in `data`, in the
  shape core's multilang form writes:

      %{"_primary_language" => "en", "et" => %{"_title" => "…", "_subtitle" => "…"}}

  Read a text with `text_in/3`, which falls back to the column when a
  language has none. `language` is something else: the book's primary
  language, the one it is written in.

  ## Contributors

  `contributors` is an ordered list of people as they are printed, not user
  accounts:

      %{"role" => "author", "name" => "Jaan Kross", "names" => %{"ru" => "Яан Кросс"}}

  `name` is the name in the site's main language; `names` holds it as written
  in other languages. Read them with `contributors_in/2`.

  `role` and `chapter_count` are not columns: `PhoenixKitBooks.Books` fills
  them in for the user it loaded the book for.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  import Ecto.Changeset

  alias PhoenixKit.Modules.Languages
  alias PhoenixKitBooks.Schemas.{Chapter, Member}

  @type t :: %__MODULE__{}

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  # One line each.
  @short_texts ~w(title subtitle series edition publisher publisher_place copyright_holder
                  keywords audience)a
  # A paragraph or more.
  @long_texts ~w(description rights credits)a
  @translatable @short_texts ++ @long_texts
  @plain ~w(language series_number subjects published_year copyright_year)a

  @contributor_roles ~w(author editor translator illustrator photographer foreword afterword
                        contributor)
  @max_contributors 50
  @max_short 300
  @max_long 5000

  schema "phoenix_kit_books" do
    field(:title, :string)
    field(:subtitle, :string)
    field(:language, :string, default: "en")
    field(:series, :string)
    field(:series_number, :string)
    field(:edition, :string)
    field(:published_year, :integer)
    field(:publisher, :string)
    field(:publisher_place, :string)
    field(:copyright_holder, :string)
    field(:copyright_year, :integer)
    field(:rights, :string)
    field(:credits, :string)
    field(:description, :string)
    field(:keywords, :string)
    field(:subjects, :string)
    field(:audience, :string)
    field(:contributors, {:array, :map}, default: [])
    field(:translation_languages, {:array, :string}, virtual: true, default: [])
    field(:settings, :map, default: %{})
    # Translations of the texts above, written by core's multilang form.
    field(:data, :map, default: %{})
    field(:created_by_uuid, UUIDv7)
    field(:trashed_at, :utc_datetime_usec)

    field(:role, :string, virtual: true)
    field(:chapter_count, :integer, virtual: true)

    has_many(:members, Member, foreign_key: :book_uuid, references: :uuid)
    has_many(:chapters, Chapter, foreign_key: :book_uuid, references: :uuid)

    timestamps(type: :utc_datetime_usec)
  end

  @doc "The texts that may be translated, as the form's field names."
  @spec translatable_fields() :: [String.t()]
  def translatable_fields, do: Enum.map(@translatable, &Atom.to_string/1)

  @doc "What a contributor may be."
  @spec contributor_roles() :: [String.t()]
  def contributor_roles, do: @contributor_roles

  @doc """
  Changeset for creating a book or editing its properties.

  `created_by_uuid` and `trashed_at` are never cast: the context sets them.
  `data` is cast: the form's language tabs write translations into it.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(book, attrs) do
    settings = book.settings || %{}
    targets = Map.get(settings, "translation_languages", [])

    %{book | translation_languages: targets}
    |> cast(attrs, @translatable ++ @plain ++ [:data, :contributors, :translation_languages])
    |> trim(@translatable ++ [:language, :series_number, :subjects])
    |> put_translation_settings(settings)
    |> validate_required([:title, :language])
    |> validate_lengths(@short_texts ++ [:series_number, :subjects], @max_short)
    |> validate_lengths(@long_texts, @max_long)
    |> validate_format(:language, ~r/\A[a-z]{2,3}(-[A-Za-z0-9]{2,8})*\z/,
      message: "must be a language code such as en or pt-BR"
    )
    |> validate_number(:published_year, greater_than: 0, less_than: 3000)
    |> validate_number(:copyright_year, greater_than: 0, less_than: 3000)
    |> validate_change(:data, &validate_data/2)
    |> update_change(:contributors, &clean_contributors/1)
    |> validate_change(:contributors, &validate_contributors/2)
  end

  defp put_translation_settings(changeset, settings) do
    primary = String.downcase(get_field(changeset, :language) || "")

    targets =
      (get_field(changeset, :translation_languages) || [])
      |> Enum.reject(&(&1 in [nil, ""] or String.downcase(&1) == primary))
      |> Enum.uniq()

    if Enum.all?(targets, &Languages.get_available_language_by_code/1) do
      changeset = put_change(changeset, :translation_languages, targets)

      if targets == Map.get(settings, "translation_languages", []) do
        changeset
      else
        put_change(changeset, :settings, Map.put(settings, "translation_languages", targets))
      end
    else
      add_error(changeset, :translation_languages, "is invalid")
    end
  end

  @doc """
  One of the book's texts in `language`, or the main-language text when that
  language has none. `language` may be a base code (`"et"`) for a stored
  dialect (`"et-EE"`). `nil` when the book has no such text at all.
  """
  @spec text_in(t(), atom(), String.t() | nil) :: String.t() | nil
  def text_in(%__MODULE__{data: data} = book, field, language) when field in @translatable do
    with true <- is_binary(language) and is_map(data),
         %{} = entry <- language_entry(data, language),
         translated when is_binary(translated) and translated != "" <-
           Map.get(entry, "_" <> Atom.to_string(field)) do
      translated
    else
      _ -> blank_to_nil(Map.get(book, field))
    end
  end

  @doc "The book's title in `language`; see `text_in/3`."
  @spec title_in(t(), String.t() | nil) :: String.t()
  def title_in(%__MODULE__{} = book, language), do: text_in(book, :title, language) || ""

  @doc """
  The contributors in printing order, each `%{role: role, name: name}` with
  the name as written in `language`.
  """
  @spec contributors_in(t(), String.t() | nil) :: [%{role: String.t(), name: String.t()}]
  def contributors_in(%__MODULE__{contributors: contributors}, language) do
    for %{"name" => name} = contributor <- contributors || [] do
      %{role: contributor["role"], name: name_in(contributor, language) || name}
    end
  end

  @doc "The name of one contributor map as written in `language`, or `nil`."
  @spec name_in(map(), String.t() | nil) :: String.t() | nil
  def name_in(%{"names" => names}, language) when is_map(names) and is_binary(language) do
    base = language_base(language)

    blank_to_nil(
      Map.get(names, language) ||
        Enum.find_value(names, fn {code, name} -> language_base(code) == base and name end)
    )
  end

  def name_in(_contributor, _language), do: nil

  defp language_entry(data, language) do
    base = language_base(language)

    case Map.get(data, language) do
      %{} = entry ->
        entry

      _ ->
        Enum.find_value(data, fn {code, value} ->
          is_map(value) and language_base(code) == base and value
        end)
    end
  end

  defp language_base(code), do: code |> String.split(["-", "_"]) |> hd() |> String.downcase()

  defp blank_to_nil(value) when is_binary(value) do
    if String.trim(value) == "", do: nil, else: value
  end

  defp blank_to_nil(_value), do: nil

  defp trim(changeset, fields) do
    Enum.reduce(fields, changeset, fn field, acc ->
      update_change(acc, field, fn
        value when is_binary(value) -> String.trim(value)
        value -> value
      end)
    end)
  end

  defp validate_lengths(changeset, fields, max) do
    Enum.reduce(fields, changeset, &validate_length(&2, &1, max: max))
  end

  # `data` arrives from a form, so from a browser: it holds strings per
  # language and nothing else.
  defp validate_data(:data, data) do
    if map_size(data) <= 200 and Enum.all?(data, &valid_entry?/1),
      do: [],
      else: [data: "is not a set of translations"]
  end

  defp valid_entry?({key, value}) when is_binary(value), do: text?(key, 50) and text?(value, 50)

  defp valid_entry?({key, value}) when is_map(value) do
    text?(key, 50) and map_size(value) <= 50 and
      Enum.all?(value, fn {field, text} -> text?(field, 50) and text?(text, @max_long) end)
  end

  defp valid_entry?(_entry), do: false

  defp text?(text, max) do
    is_binary(text) and String.valid?(text) and not String.contains?(text, <<0>>) and
      String.length(text) <= max
  end

  # A row the form added and nobody filled in is not a contributor.
  defp clean_contributors(contributors) do
    for %{} = contributor <- contributors,
        name = contributor |> Map.get("name") |> to_text() |> String.trim(),
        name != "" do
      names =
        for {code, translated} <- to_map(contributor["names"]),
            is_binary(code) and is_binary(translated) and String.trim(translated) != "",
            into: %{},
            do: {code, String.trim(translated)}

      %{"role" => to_text(contributor["role"]), "name" => name, "names" => names}
    end
  end

  defp to_text(value) when is_binary(value), do: value
  defp to_text(_value), do: ""

  defp to_map(%{} = value), do: value
  defp to_map(_value), do: %{}

  defp validate_contributors(:contributors, contributors) do
    cond do
      length(contributors) > @max_contributors ->
        [contributors: "has too many people"]

      not Enum.all?(contributors, &valid_contributor?/1) ->
        [contributors: "has a person with an unknown role or a name that is too long"]

      true ->
        []
    end
  end

  defp valid_contributor?(%{"role" => role, "name" => name, "names" => names}) do
    role in @contributor_roles and text?(name, @max_short) and map_size(names) <= 200 and
      Enum.all?(names, fn {code, translated} ->
        text?(code, 50) and text?(translated, @max_short)
      end)
  end
end
