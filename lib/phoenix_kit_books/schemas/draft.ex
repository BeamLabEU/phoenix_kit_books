defmodule PhoenixKitBooks.Schemas.Draft do
  @moduledoc "One author's working copy of a chapter, containing editor Markdown."
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  @type t :: %__MODULE__{}

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  schema "phoenix_kit_books_drafts" do
    field(:chapter_uuid, UUIDv7)
    field(:user_uuid, UUIDv7)
    field(:content, :string)
    field(:base_revision, :integer)
    field(:version, :integer, default: 0)
    timestamps(type: :utc_datetime_usec)
  end
end
