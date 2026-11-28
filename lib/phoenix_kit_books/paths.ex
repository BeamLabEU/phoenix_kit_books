defmodule PhoenixKitBooks.Paths do
  @moduledoc """
  Centralized path helpers for the Books module.

  Every path goes through `PhoenixKit.Utils.Routes.path/1`, which applies the
  host's URL prefix and locale segment. Never hardcode `"/admin/books"` in a
  LiveView or template: add a helper here and call it.
  """

  alias PhoenixKit.Utils.Routes

  @base "/admin/books"

  @doc "The books list — the module's landing page."
  @spec index() :: String.t()
  def index, do: Routes.path(@base)
end
