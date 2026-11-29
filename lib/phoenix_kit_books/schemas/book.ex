defmodule PhoenixKitBooks.Schemas.Book do
  @moduledoc """
  A book: a title, a language, its properties and an ordered set of chapters.

  A book is private to its members. Whoever creates it becomes its `owner`
  (`PhoenixKitBooks.Books.create_book/2`).

  `role` and `chapter_count` are not columns: `PhoenixKitBooks.Books` fills
  them in for the user it loaded the book for.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  import Ecto.Changeset

  alias PhoenixKitBooks.Schemas.{Chapter, Member}

  @type t :: %__MODULE__{}

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  schema "phoenix_kit_books" do
    field(:title, :string)
    field(:language, :string, default: "en")
    field(:settings, :map, default: %{})
    field(:created_by_uuid, UUIDv7)
    field(:trashed_at, :utc_datetime_usec)

    field(:role, :string, virtual: true)
    field(:chapter_count, :integer, virtual: true)

    has_many(:members, Member, foreign_key: :book_uuid, references: :uuid)
    has_many(:chapters, Chapter, foreign_key: :book_uuid, references: :uuid)

    timestamps(type: :utc_datetime_usec)
  end

  @doc """
  Changeset for creating a book or editing its properties.

  `created_by_uuid` and `trashed_at` are never cast: the context sets them.
  """
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(book, attrs) do
    book
    |> cast(attrs, [:title, :language])
    |> update_change(:title, &trim/1)
    |> update_change(:language, &trim/1)
    |> validate_required([:title, :language])
    |> validate_length(:title, max: 300)
    |> validate_format(:language, ~r/\A[a-z]{2,3}(-[A-Za-z0-9]{2,8})*\z/,
      message: "must be a language code such as en or pt-BR"
    )
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(value), do: value
end
