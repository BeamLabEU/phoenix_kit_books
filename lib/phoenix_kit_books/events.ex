defmodule PhoenixKitBooks.Events do
  @moduledoc """
  PubSub notifications, so a book open in two browsers stays current.

  One topic per book carries every change in it: the book page reloads its
  chapter list, and a chapter editor learns that the chapter it shows was
  saved by somebody else.

  Every message carries the pid that caused it; a subscriber skips its own
  with `own?/1`. A message says only what changed, never the text: the
  receiver fetches what it may see.
  """

  alias PhoenixKit.PubSubHelper

  @typedoc "A change worth telling other sessions about."
  @type message :: {:books_chapter_saved, map()} | {:books_book_changed, map()}

  @doc "The topic carrying every change in one book."
  @spec topic(String.t()) :: String.t()
  def topic(book_uuid), do: "phoenix_kit_books:book:#{book_uuid}"

  @doc "Subscribes the calling process to a book's changes."
  @spec subscribe(String.t()) :: :ok | {:error, term()}
  def subscribe(book_uuid), do: PubSubHelper.subscribe(topic(book_uuid))

  @doc "Announces that a chapter's text was saved as `revision`."
  @spec chapter_saved(String.t(), String.t(), integer()) :: :ok
  def chapter_saved(book_uuid, chapter_uuid, revision) do
    broadcast(
      book_uuid,
      {:books_chapter_saved, %{chapter_uuid: chapter_uuid, revision: revision}}
    )
  end

  @doc """
  Announces a change to the book itself or to its list of chapters: a title,
  a chapter added, renamed, moved, trashed or restored.
  """
  @spec book_changed(String.t()) :: :ok
  def book_changed(book_uuid), do: broadcast(book_uuid, {:books_book_changed, %{}})

  @doc "Whether a message came from the calling process."
  @spec own?(map()) :: boolean()
  def own?(%{origin: origin}), do: origin == self()
  def own?(_payload), do: false

  defp broadcast(book_uuid, {event, payload}) do
    # No PubSub running (a mix task, a script) is nobody to tell, not an error.
    if Process.whereis(PubSubHelper.pubsub()) do
      PubSubHelper.broadcast(topic(book_uuid), {event, Map.put(payload, :origin, self())})
    end

    :ok
  end
end
