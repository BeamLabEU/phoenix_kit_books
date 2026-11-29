defmodule PhoenixKitBooks.Web.Activity do
  @moduledoc """
  Writes the activity entry for something a person did on a Books page.

  The contexts stay free of sockets, so the LiveView that called the context
  logs the result. Metadata carries identifiers and counts only: never a
  title, and never text.
  """

  require Logger

  @doc """
  Logs `action` (`"book.created"`, `"chapter.trashed"`) against a resource.

  Never raises: a failed insert is a warning in the log, and the page carries
  on.
  """
  @spec log(Phoenix.LiveView.Socket.t(), String.t(), String.t(), String.t(), map()) :: :ok
  def log(socket, action, resource_type, resource_uuid, metadata \\ %{}) do
    opts =
      PhoenixKitWeb.Actor.opts(socket) ++
        [resource_type: resource_type, resource_uuid: resource_uuid, metadata: metadata]

    case PhoenixKit.Activity.log("books", action, opts) do
      {:ok, _entry} ->
        :ok

      {:error, reason} ->
        Logger.warning("[books] activity #{action} not logged: #{inspect(reason, limit: 5)}")
        :ok
    end
  end
end
