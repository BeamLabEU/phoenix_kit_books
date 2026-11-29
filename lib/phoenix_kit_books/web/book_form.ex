defmodule PhoenixKitBooks.Web.BookForm do
  @moduledoc """
  Helpers around a book's texts and their languages, shared by the pages.

  `viewing_language/0` is the language a title or name is shown in.
  `params/3` and `merge_contributors/4` put what the properties form sent
  where it belongs before the changeset is built: a translatable text goes to
  its column on the main language's tab and to `data` on any other, and a
  contributor's name goes to `name` or to `names[language]` the same way.
  """

  import PhoenixKitWeb.Components.MultilangForm, only: [merge_translatable_params: 4]

  alias PhoenixKit.Utils.Multilang
  alias PhoenixKitBooks.Schemas.Book

  @doc """
  The language the page is being viewed in, for showing a book's title: the
  request's language, or `nil` on a core that cannot say.
  """
  @spec viewing_language() :: String.t() | nil
  def viewing_language do
    if Code.ensure_loaded?(Multilang) and function_exported?(Multilang, :current_locale, 0),
      do: Multilang.current_locale(),
      else: Gettext.get_locale(PhoenixKitBooks.Gettext)
  rescue
    _ -> nil
  end

  @doc """
  The form's params with the texts of the language tab in view put where
  they belong: the columns on the main tab, `data` on any other.
  """
  @spec params(map(), Phoenix.LiveView.Socket.t(), Ecto.Changeset.t()) :: map()
  def params(params, socket, changeset) do
    merge_translatable_params(params, socket, Book.translatable_fields(), changeset: changeset)
  end

  @doc "Whether the language tab in view is the main language's (or there are no tabs)."
  @spec primary_tab?(map()) :: boolean()
  def primary_tab?(assigns) do
    not assigns.multilang_enabled or assigns.current_lang == assigns.primary_language
  end

  @doc """
  Applies the contributor rows the form sent (`%{"0" => %{…}}`, keyed by
  position) to the list being edited.

  On the main tab a row carries `"role"` and `"name"`. On another language's
  tab it carries `"name_in"`, that person's name as written in `language`,
  which goes to `names[language]`; a blank one removes that entry. Rows the
  form did not send, and positions the list does not have, are left alone.
  """
  @spec merge_contributors([map()], term(), String.t() | nil, boolean()) :: [map()]
  def merge_contributors(contributors, rows, language, primary?) when is_map(rows) do
    contributors
    |> Enum.with_index()
    |> Enum.map(fn {contributor, index} ->
      case Map.get(rows, Integer.to_string(index)) do
        %{} = row -> merge_contributor(contributor, row, language, primary?)
        _ -> contributor
      end
    end)
  end

  def merge_contributors(contributors, _rows, _language, _primary?), do: contributors

  defp merge_contributor(contributor, row, _language, true) do
    contributor
    |> put_text("role", row["role"])
    |> put_text("name", row["name"])
  end

  defp merge_contributor(contributor, %{"name_in" => name}, language, false)
       when is_binary(name) and is_binary(language) do
    names = Map.get(contributor, "names") || %{}

    names =
      if String.trim(name) == "",
        do: Map.delete(names, language),
        else: Map.put(names, language, name)

    Map.put(contributor, "names", names)
  end

  defp merge_contributor(contributor, _row, _language, false), do: contributor

  defp put_text(contributor, key, value) when is_binary(value),
    do: Map.put(contributor, key, value)

  defp put_text(contributor, _key, _value), do: contributor
end
