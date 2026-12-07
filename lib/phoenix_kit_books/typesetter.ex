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

  @typedoc """
  The files the document may read, by the name it reads them under. They are
  the only files it can read.
  """
  @type assets :: %{optional(String.t()) => binary()}

  @doc "The document's pages, one SVG image each, in order."
  @callback svg(source :: String.t(), assets()) :: {:ok, [String.t()]} | {:error, error()}

  @doc "The document as one PDF file."
  @callback pdf(source :: String.t(), assets()) :: {:ok, binary()} | {:error, error()}

  @doc "The document's pages as SVG images, through the configured adapter."
  @spec svg(String.t(), assets()) :: {:ok, [String.t()]} | {:error, error()}
  def svg(source, assets \\ %{}) when is_binary(source) and is_map(assets),
    do: adapter().svg(source, assets)

  @doc "The document as a PDF file, through the configured adapter."
  @spec pdf(String.t(), assets()) :: {:ok, binary()} | {:error, error()}
  def pdf(source, assets \\ %{}) when is_binary(source) and is_map(assets),
    do: adapter().pdf(source, assets)

  defp adapter,
    do: Application.get_env(:phoenix_kit_books, :typesetter, PhoenixKitBooks.Typesetter.Nif)
end
