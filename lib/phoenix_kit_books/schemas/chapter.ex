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

  use Gettext, backend: PhoenixKitBooks.Gettext

  import Ecto.Changeset

  alias PhoenixKitBooks.Schemas.{Book, ChapterRevision}

  @type t :: %__MODULE__{}

  @primary_key {:uuid, UUIDv7, autogenerate: true}
  @foreign_key_type UUIDv7

  schema "phoenix_kit_books_chapters" do
    field(:title, :string)
    field(:gallery, :map, default: %{})
    field(:kind, :string, default: "chapter")
    field(:include_in_contents, :boolean)
    field(:heading_depth, :integer, default: 0)
    field(:position, :integer, default: 0)
    field(:content, :string)
    field(:revision, :integer, default: 0)
    field(:character_count, :integer, default: 0)
    field(:word_count, :integer, default: 0)
    field(:updated_by_uuid, UUIDv7)
    field(:trashed_at, :utc_datetime_usec)

    belongs_to(:book, Book, foreign_key: :book_uuid, references: :uuid, type: UUIDv7)
    has_many(:revisions, ChapterRevision, foreign_key: :chapter_uuid, references: :uuid)

    timestamps(type: :utc_datetime_usec)
  end

  @written ~w(chapter preface appendix glossary section)
  @generated ~w(contents title_page copyright_page gallery)

  @doc "Every outline item kind: the written ones, then the generated ones."
  @spec kinds() :: [String.t()]
  def kinds, do: @written ++ @generated

  @doc "Whether the item is a page built from the outline or the book's properties."
  @spec generated?(t() | %{optional(atom()) => term(), kind: String.t()}) :: boolean()
  def generated?(item), do: item.kind in @generated

  @doc "`:ok` for an item that holds text of its own; a generated page holds none."
  @spec writable(t()) :: :ok | {:error, :generated_page}
  def writable(%__MODULE__{kind: kind}) when kind in @written, do: :ok
  def writable(_), do: {:error, :generated_page}

  @doc """
  Whether the item is listed in the table of contents: its own choice when it
  has made one, otherwise written kinds are listed and generated pages are not.
  The contents page never lists itself.
  """
  @spec included?(t() | %{optional(atom()) => term(), kind: String.t()}) :: boolean()
  def included?(%{kind: "contents"}), do: false
  def included?(%{include_in_contents: choice}) when is_boolean(choice), do: choice
  def included?(item), do: item.kind in @written

  @doc "The translated name of a kind."
  @spec label(String.t()) :: String.t()
  def label("chapter"), do: gettext("Chapter")
  def label("preface"), do: gettext("Preface")
  def label("appendix"), do: gettext("Appendix")
  def label("glossary"), do: gettext("Glossary")
  def label("section"), do: gettext("Section")
  def label("gallery"), do: gettext("Gallery")
  def label("contents"), do: gettext("Table of contents")
  def label("title_page"), do: gettext("Title page")
  def label("copyright_page"), do: gettext("Copyright page")

  @doc """
  The kinds an item may be given. A new item may be any kind; a generated
  page keeps its kind, and a written item stays a written one.
  """
  @spec editable_kinds(t()) :: [String.t()]
  def editable_kinds(%{__meta__: %{state: :built}}), do: kinds()
  def editable_kinds(%{kind: kind}) when kind in @generated, do: [kind]
  def editable_kinds(_), do: @written

  @doc "Turns the one-generated-page-per-book index into a changeset error."
  @spec unique_page(Ecto.Changeset.t()) :: Ecto.Changeset.t()
  def unique_page(changeset) do
    unique_constraint(changeset, :kind,
      name: :books_unique_generated_page,
      message: gettext("This generated page already exists in the outline.")
    )
  end

  @doc "Outline properties. Generated pages have a suggested title on creation."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(chapter, attrs) do
    changeset = cast(chapter, attrs, [:title, :kind, :include_in_contents, :heading_depth])
    kind = get_field(changeset, :kind)

    changeset =
      if chapter.__meta__.state == :built and kind in @generated and
           is_nil(get_field(changeset, :title)),
         do: put_change(changeset, :title, label(kind)),
         else: changeset

    changeset
    |> update_change(:title, &trim/1)
    |> validate_required([:title, :kind, :heading_depth])
    |> validate_inclusion(:kind, editable_kinds(chapter))
    |> validate_number(:heading_depth, greater_than_or_equal_to: 0, less_than_or_equal_to: 6)
    |> validate_length(:title, max: 300)
    |> unique_page()
    |> foreign_key_constraint(:book_uuid)
  end

  defp trim(value) when is_binary(value), do: String.trim(value)
  defp trim(value), do: value
end
