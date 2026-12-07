defmodule PhoenixKitBooks.Typesetter do
  @moduledoc """
  Turns Typst source into pages.

  A behaviour, so the engine can be replaced: the default adapter is
  `PhoenixKitBooks.Typesetter.Nif` (the Hex `typst` package), and a host
  names another with

      config :phoenix_kit_books, typesetter: MyApp.Typesetter

  The source is a whole document as `PhoenixKitBooks.Typst.Document` writes
  it. An adapter must not treat it as a template of any kind: a manuscript's
  text is in it.
  """

  @typedoc "What the engine said about source it could not typeset."
  @type error :: {:typeset, String.t()}

  @doc "The document's pages, one SVG image each, in order."
  @callback svg(source :: String.t()) :: {:ok, [String.t()]} | {:error, error()}

  @doc "The document as one PDF file."
  @callback pdf(source :: String.t()) :: {:ok, binary()} | {:error, error()}

  @doc "The document's pages as SVG images, through the configured adapter."
  @spec svg(String.t()) :: {:ok, [String.t()]} | {:error, error()}
  def svg(source) when is_binary(source), do: adapter().svg(source)

  @doc "The document as a PDF file, through the configured adapter."
  @spec pdf(String.t()) :: {:ok, binary()} | {:error, error()}
  def pdf(source) when is_binary(source), do: adapter().pdf(source)

  defp adapter,
    do: Application.get_env(:phoenix_kit_books, :typesetter, PhoenixKitBooks.Typesetter.Nif)
end
