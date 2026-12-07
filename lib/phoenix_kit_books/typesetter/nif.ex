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
      of the host.
  """
  @behaviour PhoenixKitBooks.Typesetter

  @impl true
  def svg(source), do: render(:render_to_svg, source)

  @impl true
  def pdf(source), do: render(:render_to_pdf, source)

  # Through `apply/3`: the package's NIF stubs raise until the library is
  # loaded, from which Dialyzer concludes that a direct call never returns.
  defp render(function, source) do
    Typst |> apply(function, [plain(source), [], options()]) |> result()
  end

  defp plain(source), do: String.replace(source, "<%", "<%%")

  defp options, do: [root_dir: root()]

  defp root do
    path = Path.join(System.tmp_dir!(), "phoenix_kit_books_typst_root")
    File.mkdir_p!(path)
    path
  end

  defp result({:ok, output}), do: {:ok, output}
  defp result({:error, reason}), do: {:error, {:typeset, to_string(reason)}}
end
