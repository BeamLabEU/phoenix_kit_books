defmodule PhoenixKitBooks.Schemas.ChapterRevision do
  @moduledoc """
  One saved state of a chapter.

  A row is written by every save that changes the chapter's text, holds the
  whole text, and is never edited afterwards. `number` counts up from 1 per
  chapter. A revision with a `note` is a version the author marked on purpose.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  alias PhoenixKitBooks.Schemas.Chapter

  @type t :: %__MODULE__{}

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  schema "phoenix_kit_books_chapter_revisions" do
    field(:number, :integer)
    field(:content, :string)
    field(:word_count, :integer, default: 0)
    field(:note, :string)
    field(:author_uuid, UUIDv7)

    belongs_to(:chapter, Chapter, foreign_key: :chapter_uuid, references: :uuid, type: UUIDv7)

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
