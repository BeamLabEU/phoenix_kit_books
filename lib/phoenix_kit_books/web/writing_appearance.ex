defmodule PhoenixKitBooks.Web.WritingAppearance do
  @moduledoc """
  How the chapter editor looks for one person: font, text size, line spacing
  and the width of the text column.

  The choice belongs to the person, not to a book: it is stored in their
  `custom_fields` under one reserved key and follows them into every chapter.
  A setting is a map of strings holding only what the person chose
  (`%{"font" => "serif", "size" => "18"}`); a missing key means Leaf's own
  default. Every value is one of a fixed list, so nothing a browser sends
  reaches the page's CSS unchecked.
  """

  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKit.Users.Auth
  alias PhoenixKit.Users.Auth.User
  alias PhoenixKitBooks.Books

  @typedoc "The chosen values, by setting name. A missing key is Leaf's default."
  @type t :: %{optional(String.t()) => String.t()}

  @key "books_writing_appearance"

  @fonts ~w(serif sans mono)
  @sizes ~w(14 16 18 20 22 24)
  @spacings ~w(1.4 1.6 1.8 2.0)
  # The widest the text column gets, in characters of the chosen font.
  @widths %{"narrow" => "56ch", "medium" => "68ch", "wide" => "84ch"}
  @width_order ~w(narrow medium wide)

  @allowed %{
    "font" => @fonts,
    "size" => @sizes,
    "spacing" => @spacings,
    "width" => @width_order
  }

  @doc "The `custom_fields` key the setting is stored under."
  @spec key() :: String.t()
  def key, do: @key

  @doc """
  Keeps what is a known value of a known setting and drops the rest:
  whatever a browser or an old stored map holds comes out safe to use.
  """
  @spec cast(term()) :: t()
  def cast(params) when is_map(params) do
    for {name, values} <- @allowed,
        value = params[name],
        value in values,
        into: %{},
        do: {name, value}
  end

  def cast(_), do: %{}

  @doc "The setting of the scope's user as the database has it now."
  @spec load(Books.scope()) :: t()
  def load(scope) do
    case user(scope) do
      %User{custom_fields: %{@key => stored}} -> cast(stored)
      _ -> %{}
    end
  end

  @doc """
  Stores the setting for the scope's user, leaving every other custom field
  as it is. `params` is client input: it is cast first, and the cast setting
  is what comes back.
  """
  @spec save(Books.scope(), term()) :: {:ok, t()} | {:error, :not_found}
  def save(scope, params) do
    setting = cast(params)

    with %User{} = user <- user(scope),
         {:ok, _user} <-
           Auth.merge_user_custom_fields(user, %{@key => setting},
             ensure_definitions: false,
             broadcast: false
           ) do
      {:ok, setting}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "The setting as Leaf's `appearance` attribute takes it."
  @spec to_leaf(t()) :: map()
  def to_leaf(setting) do
    setting = cast(setting)

    %{}
    |> put(:font_family, setting["font"])
    |> put(:font_size, setting["size"] && String.to_integer(setting["size"]))
    |> put(:line_height, setting["spacing"] && String.to_float(setting["spacing"]))
    |> put(:column_width, @widths[setting["width"]])
  end

  @doc "The choices of one setting as `{label, value}` pairs, Leaf's default first."
  @spec options(String.t()) :: [{String.t(), String.t()}]
  def options("font") do
    [
      default(),
      {gettext("Serif"), "serif"},
      {gettext("Sans-serif"), "sans"},
      {gettext("Monospace"), "mono"}
    ]
  end

  def options("size"), do: [default() | Enum.map(@sizes, &{&1 <> " px", &1})]
  def options("spacing"), do: [default() | Enum.map(@spacings, &{&1, &1})]

  def options("width") do
    [
      default(),
      {gettext("Narrow"), "narrow"},
      {gettext("Medium"), "medium"},
      {gettext("Wide"), "wide"}
    ]
  end

  defp default, do: {gettext("Default"), ""}

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)

  # Read from the database rather than from the scope: the scope's user was
  # loaded when the session began and may hold an older setting.
  defp user(scope) do
    case Books.user_uuid(scope) do
      nil -> nil
      uuid -> Auth.get_user(uuid)
    end
  end
end
