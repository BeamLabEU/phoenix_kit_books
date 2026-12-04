defmodule PhoenixKitBooks.Schemas.Format do
  @moduledoc """
  One output a book is made in: a PDF of one page size, the EPUB or the web
  edition. What a kind needs beyond its name is in `settings`, read through
  `PhoenixKitBooks.Formats.settings/1`.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @type t :: %__MODULE__{}

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  schema "phoenix_kit_books_formats" do
    field(:book_uuid, UUIDv7)
    field(:kind, :string)
    field(:name, :string, default: "")
    field(:position, :integer, default: 0)
    field(:settings, :map, default: %{})
    timestamps(type: :utc_datetime_usec)
  end
end
