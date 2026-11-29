defmodule PhoenixKitBooks.Schemas.Member do
  @moduledoc """
  One person's access to one book.

  Roles, most to least capable:

    * `"owner"` - everything, including the book's properties and trashing it
    * `"editor"` - write chapters
    * `"viewer"` - read only

  Only `"owner"` is handed out today, to a book's creator. The other two exist
  so that inviting collaborators needs no migration; what an invited person
  may do is decided when that feature is designed.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  import Ecto.Changeset

  alias PhoenixKitBooks.Schemas.Book

  @type t :: %__MODULE__{}

  @roles ~w(owner editor viewer)

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  schema "phoenix_kit_books_members" do
    field(:user_uuid, UUIDv7)
    field(:role, :string, default: "viewer")

    belongs_to(:book, Book, foreign_key: :book_uuid, references: :uuid, type: UUIDv7)

    timestamps(type: :utc_datetime_usec)
  end

  @doc "The roles a member may hold, most capable first."
  @spec roles() :: [String.t()]
  def roles, do: @roles

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(member, attrs) do
    member
    |> cast(attrs, [:book_uuid, :user_uuid, :role])
    |> validate_required([:user_uuid, :role])
    |> validate_inclusion(:role, @roles)
    |> unique_constraint([:book_uuid, :user_uuid], message: "is already a member of this book")
    |> foreign_key_constraint(:user_uuid, message: "is not a known user")
    |> foreign_key_constraint(:book_uuid)
  end
end
