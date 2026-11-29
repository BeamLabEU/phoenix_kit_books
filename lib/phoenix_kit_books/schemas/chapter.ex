defmodule PhoenixKitBooks.Schemas.Chapter do
  @moduledoc """
  A chapter: one document of a book, with its current text.

  `content` is Markdown with block-ID marker lines, as
  `PhoenixKitBooks.Blocks.dump/1` writes it; the editor is given
  `PhoenixKitBooks.Chapters.markdown/1`, which has none.

  `revision` is the number of the chapter's latest revision (0 before the
  first save) and the optimistic lock a save checks. `content`, `revision` and
  `word_count` are written only by `PhoenixKitBooks.Chapters.save_chapter/5`
  and `restore_revision/5`, never cast.
  """
  use Ecto.Schema
  use PhoenixKit.SchemaPrefix

  import Ecto.Changeset

  alias PhoenixKitBooks.Schemas.{Book, ChapterRevision}

  @type t :: %__MODULE__{}

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  schema "phoenix_kit_books_chapters" do
    field(:title, :string)
    field(:position, :integer, default: 0)
    field(:content, :string, default: "")
    field(:revision, :integer, default: 0)
    field(:word_count, :integer, default: 0)
    field(:updated_by_uuid, UUIDv7)
    field(:trashed_at, :utc_datetime_usec)

    belongs_to(:book, Book, foreign_key: :book_uuid, references: :uuid, type: UUIDv7)
    has_many(:revisions, ChapterRevision, foreign_key: :chapter_uuid, references: :uuid)

    timestamps(type: :utc_datetime_usec)
  end

  @doc "Changeset for creating or renaming a chapter: the title only."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(chapter, attrs) do
    chapter
    |> cast(attrs, [:title])
    |> update_change(:title, &trim/1)
    |> validate_required([:title])
    |> validate_length(:title, max: 300)
    |> foreign_key_constraint(:book_uuid)
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(value), do: value
end
