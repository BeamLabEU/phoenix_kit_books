defmodule PhoenixKitBooks.Books do
  @moduledoc """
  Books and who may open them.

  A book is private to its members. Its creator becomes its `owner`; nobody
  else sees it, in a list or by address, except a user holding
  `books.manage`, who can open and administer every book.

  Every function takes the caller's scope and decides access itself, so a
  LiveView cannot forget to. A book the caller may not open answers
  `{:error, :not_found}`, the same as one that does not exist.
  """

  import Ecto.Query

  alias PhoenixKit.Users.Auth.Scope
  alias PhoenixKitBooks.Schemas.{Book, Chapter, Member}

  @type scope :: Scope.t() | nil
  @type action :: :read | :write | :manage

  @power %{"viewer" => 1, "editor" => 2, "owner" => 3}

  defp repo, do: PhoenixKit.RepoHelper.repo()

  # ── Access ─────────────────────────────────────────────────────────

  @doc """
  Whether the scope may open and administer every book: it holds
  `books.manage`, or the superadmin key an Owner carries.
  """
  @spec manager?(scope()) :: boolean()
  def manager?(nil), do: false

  def manager?(scope) do
    Scope.can?(scope, PhoenixKitBooks.manage_permission()) or Scope.superadmin?(scope)
  end

  @doc """
  The role the scope's user holds on a book, or `nil` when they may not open
  it. A manager holds `"owner"` on every book.
  """
  @spec role(scope(), Book.t()) :: String.t() | nil
  def role(scope, %Book{uuid: book_uuid}) do
    case user_uuid(scope) do
      nil ->
        nil

      user_uuid ->
        if manager?(scope), do: "owner", else: member_role(book_uuid, user_uuid)
    end
  end

  @doc """
  Whether a role permits an action.

    * `:read` - viewer and up
    * `:write` - editor and up: chapters and their text
    * `:manage` - owner only: the book's properties, trashing it
  """
  @spec can?(String.t() | nil, action()) :: boolean()
  def can?(role, :read), do: Map.get(@power, role, 0) >= 1
  def can?(role, :write), do: Map.get(@power, role, 0) >= 2
  def can?(role, :manage), do: Map.get(@power, role, 0) >= 3

  @doc """
  Checks, against the database, that the scope's user may do `action` on the
  book. Mutating functions call this themselves; it is public for a LiveView
  that needs the answer before showing a control.
  """
  @spec authorize(scope(), Book.t(), action()) :: :ok | {:error, :unauthorized}
  def authorize(scope, %Book{} = book, action) do
    if can?(role(scope, book), action), do: :ok, else: {:error, :unauthorized}
  end

  # ── Reading ────────────────────────────────────────────────────────

  @doc """
  The books the scope's user is a member of, most recently changed first,
  each with `role` and `chapter_count` filled in.

  ## Options

    * `:show` - `:mine` (default) or `:all`. `:all` lists every book and is
      honoured only for a manager; anyone else gets their own.
    * `:trashed` - `true` lists trashed books instead of live ones.
  """
  @spec list_books(scope(), keyword()) :: [Book.t()]
  def list_books(scope, opts \\ []) do
    case user_uuid(scope) do
      nil ->
        []

      user_uuid ->
        all? = Keyword.get(opts, :show, :mine) == :all and manager?(scope)

        opts
        |> Keyword.get(:trashed, false)
        |> books_query()
        |> with_role(user_uuid, all?)
        |> repo().all()
        |> Enum.map(fn {book, role} -> %{book | role: role || "owner"} end)
        |> put_chapter_counts()
    end
  end

  @doc """
  One book by UUID, with `role` filled in.

  Answers `{:error, :not_found}` for a malformed UUID, a book that does not
  exist, a trashed book (unless `include_trashed: true`) and a book the
  scope's user may not open.
  """
  @spec fetch_book(scope(), term(), keyword()) :: {:ok, Book.t()} | {:error, :not_found}
  def fetch_book(scope, uuid, opts \\ []) do
    with {:ok, uuid} <- cast_uuid(uuid),
         %Book{} = book <- repo().get(Book, uuid),
         true <- is_nil(book.trashed_at) or Keyword.get(opts, :include_trashed, false),
         role when is_binary(role) <- role(scope, book) do
      {:ok, %{book | role: role}}
    else
      _ -> {:error, :not_found}
    end
  end

  # ── Writing ────────────────────────────────────────────────────────

  @doc "A changeset for the New book and properties forms."
  @spec change_book(Book.t(), map()) :: Ecto.Changeset.t()
  def change_book(%Book{} = book, attrs \\ %{}), do: Book.changeset(book, attrs)

  @doc """
  Creates a book and makes the scope's user its owner, in one transaction.
  """
  @spec create_book(scope(), map()) ::
          {:ok, Book.t()} | {:error, :unauthorized | Ecto.Changeset.t()}
  def create_book(scope, attrs) do
    case user_uuid(scope) do
      nil ->
        {:error, :unauthorized}

      user_uuid ->
        repo().transaction(fn -> insert_owned(user_uuid, attrs) end)
    end
  end

  @doc "Updates a book's properties: its texts, their translations and its contributors. Owner only."
  @spec update_book(scope(), Book.t(), map()) ::
          {:ok, Book.t()} | {:error, :unauthorized | :not_found | Ecto.Changeset.t()}
  def update_book(scope, %Book{} = book, attrs) do
    with :ok <- authorize(scope, book, :manage) do
      repo().transaction(fn -> write_book(book, attrs) end)
    end
  end

  # Re-read under the lock. `settings` is also written by the formats page,
  # and a copy loaded earlier would put the old map back.
  defp write_book(book, attrs) do
    case repo().one(
           from(b in Book,
             where: b.uuid == ^book.uuid and is_nil(b.trashed_at),
             lock: "FOR UPDATE"
           )
         ) do
      nil -> repo().rollback(:not_found)
      current -> save_book(current, attrs, book.role)
    end
  end

  defp save_book(current, attrs, role) do
    case current |> Book.changeset(attrs) |> repo().update() do
      {:ok, updated} -> %{updated | role: role}
      {:error, changeset} -> repo().rollback(changeset)
    end
  end

  @doc "Moves a book to the trash. Its chapters and history are kept. Owner only."
  @spec trash_book(scope(), Book.t()) ::
          {:ok, Book.t()} | {:error, :unauthorized | Ecto.Changeset.t()}
  def trash_book(scope, %Book{} = book), do: set_trashed(scope, book, DateTime.utc_now())

  @doc "Takes a book out of the trash. Owner only."
  @spec restore_book(scope(), Book.t()) ::
          {:ok, Book.t()} | {:error, :unauthorized | Ecto.Changeset.t()}
  def restore_book(scope, %Book{} = book), do: set_trashed(scope, book, nil)

  # ── Internals ──────────────────────────────────────────────────────

  @doc false
  # The scope's user UUID. Matches on the map shape, not on `%User{}`, so it
  # also reads the scopes tests build.
  @spec user_uuid(scope()) :: String.t() | nil
  def user_uuid(%Scope{user: %{uuid: uuid}}) when is_binary(uuid), do: uuid
  def user_uuid(_), do: nil

  @doc """
  Writes one key of the book's `settings` to a map, and answers the book as
  stored. For the contexts that keep a map of their own there
  (`PhoenixKitBooks.Layout`, `PhoenixKitBooks.Styles`), after they checked
  who is asking: this function checks nobody.

  `settings` is shared by several pages. The key is written while the row is
  locked, so a stale copy of the book cannot drop another key.
  """
  @spec put_setting(Book.t(), String.t(), map()) :: {:ok, Book.t()} | {:error, :not_found}
  def put_setting(%Book{} = book, key, %{} = value) when is_binary(key) do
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
                    "jsonb_set(coalesce(?, '{}'::jsonb), ARRAY[?]::text[], ?, true)",
                    b.settings,
                    ^key,
                    type(^value, :map)
                  ),
                updated_at: ^now
              ]
            ]
          ),
          []
        )

        %{
          locked
          | settings: Map.put(locked.settings || %{}, key, value),
            updated_at: now,
            role: book.role
        }
      end
    end)
  end

  @doc false
  @spec cast_uuid(term()) :: {:ok, String.t()} | :error
  def cast_uuid(uuid) when is_binary(uuid), do: Ecto.UUID.cast(uuid)
  def cast_uuid(_), do: :error

  # Runs inside the transaction: the book and its owner row land together.
  defp insert_owned(user_uuid, attrs) do
    with {:ok, book} <- repo().insert(Book.changeset(%Book{created_by_uuid: user_uuid}, attrs)),
         {:ok, _member} <- repo().insert(owner_changeset(book, user_uuid)) do
      %{book | role: "owner", chapter_count: 0}
    else
      {:error, changeset} -> repo().rollback(changeset)
    end
  end

  defp owner_changeset(book, user_uuid) do
    Member.changeset(%Member{book_uuid: book.uuid}, %{user_uuid: user_uuid, role: "owner"})
  end

  defp set_trashed(scope, book, value) do
    with :ok <- authorize(scope, book, :manage) do
      book |> Ecto.Changeset.change(trashed_at: value) |> repo().update()
    end
  end

  defp member_role(book_uuid, user_uuid) do
    repo().one(
      from(m in Member,
        where: m.book_uuid == ^book_uuid and m.user_uuid == ^user_uuid,
        select: m.role
      )
    )
  end

  defp books_query(true) do
    from(b in Book, where: not is_nil(b.trashed_at), order_by: [desc: b.updated_at, desc: b.uuid])
  end

  defp books_query(false) do
    from(b in Book, where: is_nil(b.trashed_at), order_by: [desc: b.updated_at, desc: b.uuid])
  end

  # Every book with the user's own role where they have one (a manager's
  # view), or only the books they are a member of.
  defp with_role(query, user_uuid, true) do
    from(b in query,
      left_join: m in Member,
      on: m.book_uuid == b.uuid and m.user_uuid == ^user_uuid,
      select: {b, m.role}
    )
  end

  defp with_role(query, user_uuid, false) do
    from(b in query,
      join: m in Member,
      on: m.book_uuid == b.uuid and m.user_uuid == ^user_uuid,
      select: {b, m.role}
    )
  end

  defp put_chapter_counts([]), do: []

  defp put_chapter_counts(books) do
    uuids = Enum.map(books, & &1.uuid)

    counts =
      from(c in Chapter,
        where: c.book_uuid in ^uuids and is_nil(c.trashed_at) and c.kind == "chapter",
        group_by: c.book_uuid,
        select: {c.book_uuid, count(c.uuid)}
      )
      |> repo().all()
      |> Map.new()

    Enum.map(books, &%{&1 | chapter_count: Map.get(counts, &1.uuid, 0)})
  end
end
