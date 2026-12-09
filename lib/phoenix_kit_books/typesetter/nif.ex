defmodule PhoenixKitBooks.Typesetter.Nif do
  @moduledoc """
  The default typesetter: Typst inside the VM, through the Hex `typst`
  package's precompiled NIF. It runs on a dirty scheduler.

  Two things about that package are handled here and nowhere else:

    * It runs the source through EEx before Typst sees it, so `<%` in a
      manuscript would be Elixir code. Every `<%` is written as EEx's own
      escape for it.
    * Typst resolves file paths against a root directory. The root given is
      an empty directory of this module's own, so a document can read no file
      of the host: only the assets it was given, which the package holds in
      memory.

  Typst is also given the fonts this module ships (`priv/fonts`), beside the
  ones it carries in itself. It is not told to look at the host's.
  """
  @behaviour PhoenixKitBooks.Typesetter

  @impl true
  def svg(source, assets), do: render(:render_to_svg, source, assets)

  @impl true
  def pdf(source, assets), do: render(:render_to_pdf, source, assets)

  @doc """
  The document as a PDF that keeps to the PDF standards named, as Typst
  names them (`"a-1b"`), or the reason it does not. A way to check a
  document: PDF/A-1b allows nothing transparent, for one.
  """
  @spec pdf(String.t(), PhoenixKitBooks.Typesetter.assets(), [String.t()]) ::
          {:ok, binary()} | {:error, PhoenixKitBooks.Typesetter.error()}
  def pdf(source, assets, standards) when is_list(standards),
    do: render(:render_to_pdf, source, assets, pdf_standards: standards)

  # Through `apply/3`: the package's NIF stubs raise until the library is
  # loaded, from which Dialyzer concludes that a direct call never returns.
  defp render(function, source, assets, more \\ []) do
    options = [root_dir: root(), assets: Map.to_list(assets), extra_fonts: [fonts()]] ++ more
    Typst |> apply(function, [plain(source), [], options]) |> result()
  end

  defp plain(source), do: String.replace(source, "<%", "<%%")

  defp fonts, do: Application.app_dir(:phoenix_kit_books, "priv/fonts")

  defp root do
    path = Path.join(System.tmp_dir!(), "phoenix_kit_books_typst_root")
    File.mkdir_p!(path)
    path
  end

  defp result({:ok, output}), do: {:ok, output}
  defp result({:error, reason}), do: {:error, {:typeset, to_string(reason)}}
end
