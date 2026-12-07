defmodule PhoenixKitBooks.Styles do
  @moduledoc """
  A book's text styles: how its text is set.

  Three groups of options (`options/0` lists them in the order a form shows
  them):

    * the text: typeface, size, line spacing, alignment, how a paragraph is
      told from the one before it, and hyphenation;
    * the headings: their typeface;
    * a chapter opening: the title's size and alignment, whether a chapter's
      number is shown, how far down the page it starts, and whether it starts
      on a right-hand page.

  Every option is a choice from a short list (`choices/1`) or a switch. They
  are names, not measurements: `"leading" => "loose"`, not a length. What a
  name comes to is the business of whatever sets the text
  (`PhoenixKitBooks.Typst.Document` for a PDF; an EPUB and the web edition
  will read the same names as CSS).

  The styles are kept in the book's `settings` under `"styles"` and belong to
  the book: every format uses them. `read/1` answers them over the defaults,
  so a book that never changed one has the built-in look, and an option added
  later needs no migration.

  ## Typefaces

  `fonts/0` are the families a book may be set in: the ones this module
  ships in `priv/fonts` (each under the SIL Open Font License, its text
  beside the files) and the two Typst carries in itself. A book is therefore
  set the same on every host; a family installed on one server is not
  offered. Every family has Latin and Cyrillic, upright and italic, regular
  and bold. A new family is its files in `priv/fonts` and its name here.

  Everyone who may open the book may read its styles; only its owner changes
  them.
  """

  alias PhoenixKitBooks.Books
  alias PhoenixKitBooks.Schemas.Book

  @serif ["EB Garamond", "Libertinus Serif", "Literata", "New Computer Modern", "PT Serif"] ++
           ["Source Serif 4"]
  @sans ["PT Sans", "Source Sans 3"]
  @fonts @serif ++ @sans

  @choices [
    {"font", @fonts},
    {"size", ~w(9 9.5 10 10.5 11 11.5 12)},
    {"leading", ~w(tight normal loose)},
    {"align", ~w(justify left)},
    {"paragraphs", ~w(indent space)},
    {"heading_font", ["same" | @fonts]},
    {"opening_title", ~w(small medium large)},
    {"opening_align", ~w(left center)},
    {"opening_sink", ~w(none small large)},
    {"opening_page", ~w(any right)}
  ]
  @switches ~w(hyphenate opening_number)

  @options ~w(font size leading align paragraphs hyphenate heading_font
              opening_title opening_align opening_number opening_sink opening_page)

  @defaults %{
    "font" => "Libertinus Serif",
    "size" => "10.5",
    "leading" => "normal",
    "align" => "justify",
    "paragraphs" => "indent",
    "hyphenate" => true,
    "heading_font" => "same",
    "opening_title" => "medium",
    "opening_align" => "left",
    "opening_number" => true,
    "opening_sink" => "small",
    "opening_page" => "any"
  }

  @type t :: %{required(String.t()) => String.t() | boolean()}

  @doc "Every option, in the order a form shows them."
  @spec options() :: [String.t()]
  def options, do: @options

  @doc "What an option may be set to, for the options that are a choice; `[]` for a switch."
  @spec choices(String.t()) :: [String.t()]
  def choices(option) do
    case List.keyfind(@choices, option, 0) do
      {_option, choices} -> choices
      nil -> []
    end
  end

  @doc "The typefaces a book may be set in, by kind."
  @spec fonts() :: [{:serif | :sans, [String.t()]}]
  def fonts, do: [serif: @serif, sans: @sans]

  @doc "Whether an option is a switch."
  @spec switch?(String.t()) :: boolean()
  def switch?(option), do: option in @switches

  @doc "The built-in styles."
  @spec defaults() :: t()
  def defaults, do: @defaults

  @doc "The book's styles, every option present: what is stored and holds, over the defaults."
  @spec read(Book.t()) :: t()
  def read(%Book{settings: settings}) do
    stored =
      case settings do
        %{"styles" => %{} = stored} -> stored
        _ -> %{}
      end

    Map.new(@defaults, fn {option, default} ->
      case check(option, Map.get(stored, option)) do
        {:ok, value} -> {option, value}
        :error -> {option, default}
      end
    end)
  end

  @doc """
  `styles` with what a form sent. An option the form did not send keeps what
  it had; a switch is `"true"` or `"false"`.

  `{:error, {:style_fields, [option]}}` names what it cannot take.
  """
  @spec cast(t(), term()) :: {:ok, t()} | {:error, {:style_fields, [String.t()]}}
  def cast(%{} = styles, %{} = params) do
    {styles, bad} =
      Enum.reduce(@options, {styles, []}, fn option, {styles, bad} ->
        case Map.fetch(params, option) do
          :error -> {styles, bad}
          {:ok, sent} -> cast_option(option, sent, styles, bad)
        end
      end)

    if bad == [], do: {:ok, styles}, else: {:error, {:style_fields, Enum.reverse(bad)}}
  end

  def cast(_styles, _params), do: {:error, {:style_fields, []}}

  defp cast_option(option, sent, styles, bad) do
    sent = if option in @switches, do: switch(sent), else: sent

    case check(option, sent) do
      {:ok, value} -> {Map.put(styles, option, value), bad}
      :error -> {styles, [option | bad]}
    end
  end

  defp switch(value) when value in [true, "true"], do: true
  defp switch(value) when value in [false, "false"], do: false
  defp switch(value), do: value

  defp check(option, value) when option in @switches do
    if is_boolean(value), do: {:ok, value}, else: :error
  end

  defp check(option, value) do
    if is_binary(value) and value in choices(option), do: {:ok, value}, else: :error
  end

  @doc """
  Stores the book's styles. Owner only. `styles` is what `read/1` or `cast/2`
  answered; it is checked again before it is written.
  """
  @spec put(Books.scope(), Book.t(), term()) ::
          {:ok, Book.t()}
          | {:error, :not_found | :unauthorized | {:style_fields, [String.t()]}}
  def put(scope, %Book{} = book, styles) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :manage),
         {:ok, styles} <- checked(styles) do
      Books.put_setting(book, "styles", styles)
    end
  end

  defp checked(%{} = styles), do: cast(@defaults, Map.take(styles, @options))
  defp checked(_styles), do: {:error, {:style_fields, []}}
end
