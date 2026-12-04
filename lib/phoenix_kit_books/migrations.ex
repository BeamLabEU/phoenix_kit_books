defmodule PhoenixKitBooks.Migrations do
  @moduledoc """
  Versioned migration coordinator for `phoenix_kit_books`, returned from
  `PhoenixKitBooks.migration_module/0`.

  `mix phoenix_kit.update` compares `migrated_version_runtime/1` (what is
  installed) with `current_version/0` (what the code needs) and, when behind,
  generates a host migration whose `up/0` calls `up/1` here. The host's
  `--prefix` (a named-schema install) is honoured throughout.

  The installed version is kept in a `COMMENT ON TABLE` on `phoenix_kit_books`,
  so "not installed" and "installed at V1" can be told apart.

  A version step is immutable once released: a schema change is a new version,
  never an edit to an old one.

  ## Tables (V1)

  | Table | Holds |
  |---|---|
  | `phoenix_kit_books` | A book and its properties |
  | `phoenix_kit_books_members` | Who may open a book, and in which role |
  | `phoenix_kit_books_chapters` | A chapter and its current text |
  | `phoenix_kit_books_chapter_revisions` | A chapter's history, one row per save |

  Versions:

    * `0` - tables absent (not installed)
    * `1` - all four tables present
  """

  use Ecto.Migration

  alias Ecto.Adapters.SQL
  alias PhoenixKit.Migrations.Postgres.Helpers
  alias PhoenixKitBooks.Blocks

  @initial_version 1
  @current_version 8
  @default_prefix "public"
  @version_table "phoenix_kit_books"

  @tables ~w(
    phoenix_kit_books
    phoenix_kit_books_members
    phoenix_kit_books_chapters
    phoenix_kit_books_chapter_revisions
  )

  @doc "The version this code expects the schema to be at."
  @spec current_version() :: pos_integer()
  def current_version, do: @current_version

  @doc "Runs migrations up to and including the target version. Migration context only."
  @spec up(keyword()) :: :ok
  def up(opts \\ []) do
    opts = with_defaults(opts, @current_version)

    case read_version(repo(), opts.escaped_prefix) do
      # Refuse rather than stamp a version onto tables this module does not
      # recognise: `create_if_not_exists` cannot reshape them, so carrying on
      # would report success and leave the app to crash on its first query.
      :incompatible ->
        raise incompatible_error(opts.prefix)

      0 ->
        change(@initial_version..opts.version, :up, opts)

      installed when installed < opts.version ->
        change((installed + 1)..opts.version, :up, opts)

      installed ->
        # Already there. Stamp anyway, so a version found by inspection (the
        # comment was lost in a dump) is written down. `max/2` because the
        # tables can be ahead of the requested target.
        record_version(opts, max(installed, opts.version))
    end

    :ok
  end

  @doc "Rolls back to the target version (default 0). Migration context only."
  @spec down(keyword()) :: :ok
  def down(opts \\ []) do
    opts = with_defaults(opts, 0)

    # Unrecognised tables must still be droppable, or there is no way out of
    # the state `up/1` refuses.
    installed =
      case read_version(repo(), opts.escaped_prefix) do
        :incompatible -> @current_version
        version -> version
      end

    if installed > opts.version, do: change(installed..(opts.version + 1)//-1, :down, opts)

    :ok
  end

  @doc """
  The version installed in the database: 0 when the tables are absent, and
  also 0 when they exist in a shape this module does not know (`up/1` then
  raises with the details). Migration context only.
  """
  @spec migrated_version(keyword()) :: non_neg_integer()
  def migrated_version(opts \\ []) do
    opts = with_defaults(opts, @initial_version)
    normalize(read_version(repo(), opts.escaped_prefix))
  end

  @doc """
  `migrated_version/1` for use outside a migration (`mix phoenix_kit.update`):
  reads through PhoenixKit's configured repo. Never raises.
  """
  @spec migrated_version_runtime(keyword()) :: non_neg_integer()
  def migrated_version_runtime(opts \\ []) do
    opts = with_defaults(opts, @initial_version)
    normalize(read_version(PhoenixKit.RepoHelper.repo(), opts.escaped_prefix))
  rescue
    _ -> 0
  end

  # ── V1 ─────────────────────────────────────────────────────────────

  # `uuid_generate_v7()` is core's, created by its first migration; this
  # module's migration only ever runs after core is installed.
  defp up_v1(prefix) do
    up_v1_books(prefix)
    up_v1_members(prefix)
    up_v1_chapters(prefix)
    up_v1_revisions(prefix)
  end

  defp up_v1_books(prefix) do
    create_if_not_exists table(:phoenix_kit_books, primary_key: false, prefix: prefix) do
      uuid_primary_key(prefix)

      add(:title, :text, null: false)
      add(:language, :string, null: false, default: "en")
      # The book's properties: the page sizes and output formats its author
      # chose, and whatever the properties panel grows next.
      add(:settings, :map, null: false, default: %{})
      # No foreign key: a deleted user must not take a book with them.
      add(:created_by_uuid, :uuid)
      add(:trashed_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(index(:phoenix_kit_books, [:trashed_at, :updated_at], prefix: prefix))
  end

  defp up_v1_members(prefix) do
    create_if_not_exists table(:phoenix_kit_books_members, primary_key: false, prefix: prefix) do
      uuid_primary_key(prefix)

      add(:book_uuid, book_reference(prefix), null: false)

      # Core's users table is part of its public schema contract. Deleting a
      # user removes their memberships; a book left without an owner stays,
      # reachable by an administrator.
      add(
        :user_uuid,
        references(:phoenix_kit_users,
          column: :uuid,
          type: :uuid,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:role, :string, null: false, default: "viewer")

      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(
      unique_index(:phoenix_kit_books_members, [:book_uuid, :user_uuid], prefix: prefix)
    )

    create_if_not_exists(index(:phoenix_kit_books_members, [:user_uuid], prefix: prefix))
  end

  defp up_v1_chapters(prefix) do
    create_if_not_exists table(:phoenix_kit_books_chapters, primary_key: false, prefix: prefix) do
      uuid_primary_key(prefix)

      add(:book_uuid, book_reference(prefix), null: false)
      add(:title, :text, null: false)
      # Reading order within the book. Not unique: a reorder rewrites several
      # rows, and a unique index would reject the states in between.
      add(:position, :integer, null: false, default: 0)
      # Markdown with block-ID marker lines (`PhoenixKitBooks.Blocks`).
      add(:content, :text, null: false, default: "")
      # The number of the latest revision; 0 before the first save. Also the
      # optimistic lock a save checks.
      add(:revision, :integer, null: false, default: 0)
      add(:word_count, :integer, null: false, default: 0)
      add(:updated_by_uuid, :uuid)
      add(:trashed_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(
      index(:phoenix_kit_books_chapters, [:book_uuid, :position], prefix: prefix)
    )
  end

  defp up_v1_revisions(prefix) do
    create_if_not_exists table(:phoenix_kit_books_chapter_revisions,
                           primary_key: false,
                           prefix: prefix
                         ) do
      uuid_primary_key(prefix)

      add(
        :chapter_uuid,
        references(:phoenix_kit_books_chapters,
          column: :uuid,
          type: :uuid,
          on_delete: :delete_all,
          prefix: prefix
        ),
        null: false
      )

      add(:number, :integer, null: false)
      # The whole text, not a delta: any two revisions compare without replay.
      add(:content, :text, null: false)
      add(:word_count, :integer, null: false, default: 0)
      # Set when the author marked this revision on purpose (a named version).
      add(:note, :text)
      add(:author_uuid, :uuid)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create_if_not_exists(
      unique_index(:phoenix_kit_books_chapter_revisions, [:chapter_uuid, :number], prefix: prefix)
    )
  end

  # V2: translations of a book's short texts (its title), in the shape core's
  # multilang form reads and writes. A column of its own, because that form
  # restructures the whole map it is pointed at; `settings` holds other things.
  defp up_v2(prefix) do
    alter table(:phoenix_kit_books, prefix: prefix) do
      add_if_not_exists(:data, :map, null: false, default: %{})
    end
  end

  defp down_v2(prefix) do
    alter table(:phoenix_kit_books, prefix: prefix) do
      remove_if_exists(:data, :map)
    end
  end

  # V3: what a title page, a copyright page and a catalogue entry are made
  # from. Every text here may also have translations in `data`. `contributors`
  # is a list of `%{"role", "name", "names" => %{language => name}}`.
  @v3_texts ~w(subtitle series series_number edition publisher publisher_place
               copyright_holder rights credits description keywords subjects audience)a

  defp up_v3(prefix) do
    alter table(:phoenix_kit_books, prefix: prefix) do
      for column <- @v3_texts, do: add_if_not_exists(column, :text)
      add_if_not_exists(:published_year, :integer)
      add_if_not_exists(:copyright_year, :integer)
      add_if_not_exists(:contributors, {:array, :map}, null: false, default: [])
    end
  end

  defp down_v3(prefix) do
    alter table(:phoenix_kit_books, prefix: prefix) do
      for column <- @v3_texts, do: remove_if_exists(column, :text)
      remove_if_exists(:published_year, :integer)
      remove_if_exists(:copyright_year, :integer)
      remove_if_exists(:contributors, {:array, :map})
    end
  end

  defp up_v4(prefix) do
    create_if_not_exists table(:phoenix_kit_books_drafts, primary_key: false, prefix: prefix) do
      uuid_primary_key(prefix)

      add(
        :chapter_uuid,
        references(:phoenix_kit_books_chapters,
          column: :uuid,
          type: :uuid,
          prefix: prefix,
          on_delete: :delete_all
        ),
        null: false
      )

      add(
        :user_uuid,
        references(:phoenix_kit_users,
          column: :uuid,
          type: :uuid,
          prefix: prefix,
          on_delete: :delete_all
        ),
        null: false
      )

      add(:content, :text, null: false)
      add(:base_revision, :integer, null: false)
      add(:version, :integer, null: false)
      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(
      unique_index(:phoenix_kit_books_drafts, [:chapter_uuid, :user_uuid], prefix: prefix)
    )
  end

  defp up_v5(prefix) do
    alter table(:phoenix_kit_books_chapters, prefix: prefix) do
      add_if_not_exists(:character_count, :integer, null: false, default: 0)
    end

    execute(fn -> backfill_character_counts(prefix) end)
  end

  defp backfill_character_counts(prefix) do
    table = Helpers.qualify_table("phoenix_kit_books_chapters", prefix)

    repo()
    |> SQL.stream("SELECT uuid, content FROM #{table} WHERE content <> ''", [], max_rows: 20)
    |> Stream.flat_map(& &1.rows)
    |> Enum.each(fn [uuid, content] ->
      count = content |> Blocks.parse() |> Blocks.character_count()
      repo().query!("UPDATE #{table} SET character_count = $1 WHERE uuid = $2", [count, uuid])
    end)
  end

  defp down_v5(prefix) do
    alter table(:phoenix_kit_books_chapters, prefix: prefix) do
      remove_if_exists(:character_count, :integer)
    end
  end

  defp up_v6(prefix) do
    alter table(:phoenix_kit_books_chapters, prefix: prefix) do
      add_if_not_exists(:kind, :string, null: false, default: "chapter")
      add_if_not_exists(:include_in_contents, :boolean)
      add_if_not_exists(:heading_depth, :integer, null: false, default: 0)
    end

    create_if_not_exists(
      unique_index(:phoenix_kit_books_chapters, [:book_uuid, :kind],
        name: :books_unique_generated_page,
        prefix: prefix,
        where: "trashed_at IS NULL AND kind IN ('contents','title_page','copyright_page')"
      )
    )
  end

  defp down_v6(prefix) do
    drop_if_exists(
      index(:phoenix_kit_books_chapters, [:book_uuid, :kind],
        name: :books_unique_generated_page,
        prefix: prefix
      )
    )

    alter table(:phoenix_kit_books_chapters, prefix: prefix) do
      remove_if_exists(:heading_depth, :integer)
      remove_if_exists(:include_in_contents, :boolean)
      remove_if_exists(:kind, :string)
    end
  end

  defp up_v7(prefix) do
    alter table(:phoenix_kit_books_chapters, prefix: prefix) do
      add_if_not_exists(:gallery, :map, default: %{}, null: false)
    end
  end

  defp down_v7(prefix) do
    alter table(:phoenix_kit_books_chapters, prefix: prefix) do
      remove_if_exists(:gallery, :map)
    end
  end

  # One EPUB and one web edition per book; as many PDFs as it has page sizes.
  defp up_v8(prefix) do
    create_if_not_exists table(:phoenix_kit_books_formats, primary_key: false, prefix: prefix) do
      uuid_primary_key(prefix)
      add(:book_uuid, book_reference(prefix), null: false)
      add(:kind, :string, null: false)
      add(:name, :string, null: false, default: "")
      add(:position, :integer, null: false, default: 0)
      add(:settings, :map, null: false, default: %{})
      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(index(:phoenix_kit_books_formats, [:book_uuid], prefix: prefix))

    create_if_not_exists(
      unique_index(:phoenix_kit_books_formats, [:book_uuid, :kind],
        where: "kind <> 'pdf'",
        name: :books_one_reflowing_format,
        prefix: prefix
      )
    )
  end

  defp down_v1(prefix) do
    drop_if_exists(table(:phoenix_kit_books_chapter_revisions, prefix: prefix))
    drop_if_exists(table(:phoenix_kit_books_chapters, prefix: prefix))
    drop_if_exists(table(:phoenix_kit_books_members, prefix: prefix))
    drop_if_exists(table(:phoenix_kit_books, prefix: prefix))
  end

  defp uuid_primary_key(prefix) do
    add(:uuid, :uuid,
      primary_key: true,
      null: false,
      default: fragment(Helpers.uuid_v7_call(prefix))
    )
  end

  defp book_reference(prefix) do
    references(:phoenix_kit_books,
      column: :uuid,
      type: :uuid,
      on_delete: :delete_all,
      prefix: prefix
    )
  end

  # ── Internals ──────────────────────────────────────────────────────

  defp change(range, direction, opts) do
    Enum.each(range, fn version -> apply_step(version, direction, opts.prefix) end)

    case direction do
      :up -> record_version(opts, Enum.max(range))
      :down -> record_version(opts, max(Enum.min(range) - 1, 0))
    end
  end

  defp apply_step(1, :up, prefix), do: up_v1(prefix)
  defp apply_step(1, :down, prefix), do: down_v1(prefix)
  defp apply_step(2, :up, prefix), do: up_v2(prefix)
  defp apply_step(2, :down, prefix), do: down_v2(prefix)
  defp apply_step(3, :up, prefix), do: up_v3(prefix)
  defp apply_step(3, :down, prefix), do: down_v3(prefix)

  defp apply_step(4, :up, prefix), do: up_v4(prefix)

  defp apply_step(4, :down, prefix),
    do: drop_if_exists(table(:phoenix_kit_books_drafts, prefix: prefix))

  defp apply_step(5, :up, prefix), do: up_v5(prefix)
  defp apply_step(5, :down, prefix), do: down_v5(prefix)

  defp apply_step(6, :up, prefix), do: up_v6(prefix)
  defp apply_step(6, :down, prefix), do: down_v6(prefix)

  defp apply_step(7, :up, prefix), do: up_v7(prefix)
  defp apply_step(7, :down, prefix), do: down_v7(prefix)

  defp apply_step(8, :up, prefix), do: up_v8(prefix)

  defp apply_step(8, :down, prefix),
    do: drop_if_exists(table(:phoenix_kit_books_formats, prefix: prefix))

  defp record_version(_opts, 0), do: :ok

  defp record_version(%{prefix: prefix}, version) do
    execute("COMMENT ON TABLE #{Helpers.qualify_table(@version_table, prefix)} IS '#{version}'")
  end

  defp with_defaults(opts, version) do
    opts = Enum.into(opts, %{prefix: @default_prefix, version: version})
    Map.put(opts, :escaped_prefix, String.replace(opts.prefix, "'", "\\'"))
  end

  # Callers that must return a plain integer report unrecognised tables as "not
  # installed": the update task then generates a migration, and running it
  # raises from `up/1` with instructions.
  defp normalize(:incompatible), do: 0
  defp normalize(version) when is_integer(version), do: version

  # The comment is the source of truth, but a dump can drop it. An unstamped
  # table is then resolved by looking at what exists, not by assuming.
  defp read_version(repo, escaped_prefix) do
    if table_exists?(repo, escaped_prefix, @version_table) do
      case stamped_version(repo, escaped_prefix) do
        {:ok, version} -> version
        :unstamped -> infer_version(repo, escaped_prefix)
      end
    else
      0
    end
  end

  defp infer_version(repo, escaped_prefix) do
    if Enum.all?(@tables, &table_exists?(repo, escaped_prefix, &1)), do: 1, else: :incompatible
  end

  defp table_exists?(repo, escaped_prefix, table) do
    query = """
    SELECT EXISTS (
      SELECT FROM information_schema.tables
      WHERE table_name = '#{table}'
      AND table_schema = '#{escaped_prefix}'
    )
    """

    match?({:ok, %{rows: [[true]]}}, repo.query(query, [], log: false))
  end

  defp stamped_version(repo, escaped_prefix) do
    query = """
    SELECT pg_catalog.obj_description(pg_class.oid, 'pg_class')
    FROM pg_class
    LEFT JOIN pg_namespace ON pg_namespace.oid = pg_class.relnamespace
    WHERE pg_class.relname = '#{@version_table}'
    AND pg_namespace.nspname = '#{escaped_prefix}'
    """

    case repo.query(query, [], log: false) do
      {:ok, %{rows: [[comment]]}} -> parse_version_comment(comment)
      _ -> :unstamped
    end
  end

  @doc false
  # A comment that is not a bare integer is somebody else's annotation.
  @spec parse_version_comment(term()) :: {:ok, non_neg_integer()} | :unstamped
  def parse_version_comment(comment) when is_binary(comment) do
    case Integer.parse(String.trim(comment)) do
      {version, ""} when version >= 0 -> {:ok, version}
      _ -> :unstamped
    end
  end

  def parse_version_comment(_), do: :unstamped

  defp incompatible_error(prefix) do
    tables =
      Enum.map_join(Enum.reverse(@tables), ",\n", &"                         #{prefix}.#{&1}")

    """
    phoenix_kit_books exists in schema "#{prefix}" but the books tables match no \
    version this module knows, and carry no version comment.

    Most likely an interrupted first install created some tables and not \
    others. Nothing is migrated in place, because the tables may hold books \
    only you can judge.

    To see what is there:

        \\dt #{prefix}.phoenix_kit_books*

    If the tables are empty, drop them and run the migration again:

        DROP TABLE IF EXISTS
    #{tables} CASCADE;
    """
  end
end
