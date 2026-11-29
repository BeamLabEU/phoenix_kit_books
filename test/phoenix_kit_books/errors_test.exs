defmodule PhoenixKitBooks.ErrorsTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias PhoenixKitBooks.Errors
  alias PhoenixKitBooks.Schemas.Book

  @reasons ~w(unauthorized not_found stale not_text too_large invalid_order)a

  test "every reason the contexts return has its own sentence" do
    fallback = capture_log(fn -> send(self(), Errors.message(:nobody_knows_this)) end)
    assert_received fallback_message
    assert fallback =~ "no message for error"

    messages = Enum.map(@reasons, &Errors.message/1)
    assert Enum.all?(messages, &(is_binary(&1) and &1 != fallback_message))
    assert messages == Enum.uniq(messages)
  end

  test "unwraps an error tuple" do
    assert Errors.message({:error, :stale}) == Errors.message(:stale)
  end

  test "a changeset becomes its field errors" do
    changeset = Book.changeset(%Book{}, %{title: ""})
    assert Errors.message(changeset) =~ "title"
    assert Errors.for_log(changeset) =~ "title"
  end

  test "for_log/1 bounds what it prints" do
    assert String.length(Errors.for_log({:weird, String.duplicate("x", 10_000)})) < 400
  end
end
