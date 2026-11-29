defmodule PhoenixKitBooks.ChapterOrderConcurrencyTest do
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias PhoenixKitBooks.{Chapters, LiveCase}
  alias PhoenixKitBooks.Schemas.Book
  alias PhoenixKitBooks.Test.Repo

  @moduletag :integration

  # Real commits on independent connections are necessary to exercise lock
  # waits and READ COMMITTED visibility. Each test owns its disposable book.
  setup do
    book = Sandbox.unboxed_run(Repo, fn -> Repo.insert!(%Book{title: "Ordering"}) end)
    on_exit(fn -> Sandbox.unboxed_run(Repo, fn -> Repo.delete!(book) end) end)
    %{book: book, scope: LiveCase.fake_scope(permissions: ["books", "*"])}
  end

  test "a waiting relative move starts from the first editor's committed order", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      %{book: book, scope: scope} = ctx

      [a, b, c] =
        for title <- ~w(A B C) do
          {:ok, chapter} = Chapters.create_chapter(scope, book, %{title: title})
          chapter.uuid
        end

      contend(
        fn -> Chapters.move_chapter(scope, book, a, "down") end,
        fn -> Chapters.move_chapter(scope, book, c, "up") end
      )

      assert Enum.map(Chapters.list_chapters(book), & &1.uuid) == [b, c, a]
    end)
  end

  test "a full reorder revalidates membership after a concurrent insertion", ctx do
    Sandbox.unboxed_run(Repo, fn ->
      %{book: book, scope: scope} = ctx
      {:ok, first} = Chapters.create_chapter(scope, book, %{title: "First"})

      assert {:error, :invalid_order} =
               contend(
                 fn -> Chapters.create_chapter(scope, book, %{title: "Second"}) end,
                 fn -> Chapters.reorder_chapters(scope, book, [first.uuid]) end
               )

      assert Enum.map(Chapters.list_chapters(book), & &1.title) == ["First", "Second"]
    end)
  end

  defp contend(first, second) do
    parent = self()

    {:ok, task} =
      Repo.transaction(fn ->
        first.()

        task = Task.async(fn -> run_on_connection(parent, second) end)

        assert_receive {:connection, pid}, 5000

        assert wait_until_blocked(pid)

        task
      end)

    Task.await(task)
  end

  defp run_on_connection(parent, operation) do
    Sandbox.unboxed_run(Repo, fn ->
      [[pid]] = Repo.query!("SELECT pg_backend_pid()").rows
      send(parent, {:connection, pid})
      operation.()
    end)
  end

  defp wait_until_blocked(pid) do
    Enum.any?(1..200, fn _ ->
      case Repo.query!("SELECT pg_backend_pid() = ANY(pg_blocking_pids($1))", [pid]).rows do
        [[true]] ->
          true

        _ ->
          Process.sleep(10)
          false
      end
    end)
  end
end
