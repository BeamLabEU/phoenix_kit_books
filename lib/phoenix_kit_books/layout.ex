defmodule PhoenixKitBooks.Layout do
  @moduledoc """
  A book's page templates: what stands in the header and the footer of its
  pages.

  A book has one template per kind of page (`masters/0`):

    * `"body"` - a page of running text;
    * `"opening"` - a page an outline item opens on.

  A title page and a copyright page carry no header or footer.

  A template has a header and a footer (`areas/0`), each written once for a
  left-hand page (`"verso"`) and once for a right-hand page (`"recto"`), and
  each of those has three slots: `"left"`, `"center"` and `"right"`. A format
  whose pages do not face uses the right-hand page for every page.

  A slot holds one thing (`kinds/0`): nothing, the page number, the book's
  title, the title of the outline item the page is in, the book's authors, or
  a text of the author's own:

      %{"kind" => "page"}
      %{"kind" => "text", "text" => "Proof copy"}

  The templates are data, not Typst code: `PhoenixKitBooks.Typst.Document`
  writes them as code, so an author can change a page without being able to
  run anything. They are kept in the book's `settings` under `"layout"`, and
  belong to the book: every PDF format uses them. `read/1` answers them over
  the defaults, so a book that never changed one has the built-in look.

  Everyone who may open the book may read them; only its owner changes them.
  """
  import Ecto.Query

  alias PhoenixKitBooks.Books
  alias PhoenixKitBooks.Schemas.Book

  @masters ~w(body opening)
  @areas ~w(header footer)
  @sides ~w(verso recto)
  @slots ~w(left center right)
  @kinds ~w(none page title chapter author text)
  @max_text 200

  @type slot :: %{required(String.t()) => String.t()}
  @type t :: %{required(String.t()) => map()}

  defp repo, do: PhoenixKit.RepoHelper.repo()

  @doc "The kinds of page that have a template, in the order they are offered."
  @spec masters() :: [String.t()]
  def masters, do: @masters

  @doc "The parts of a page a template fills."
  @spec areas() :: [String.t()]
  def areas, do: @areas

  @doc "The pages of a spread: the left-hand one, then the right-hand one."
  @spec sides() :: [String.t()]
  def sides, do: @sides

  @doc "The places across a header or footer."
  @spec slots() :: [String.t()]
  def slots, do: @slots

  @doc "What a slot can hold."
  @spec kinds() :: [String.t()]
  def kinds, do: @kinds

  @doc """
  The built-in templates. A page of text has the book's title at the outer
  edge of a left-hand page's header, the item's title at the outer edge of a
  right-hand page's, and the page number centred below. An opening page has
  the page number only.
  """
  @spec defaults() :: t()
  def defaults do
    number = %{"verso" => row(%{"center" => "page"}), "recto" => row(%{"center" => "page"})}

    %{
      "masters" => %{
        "body" => %{
          "header" => %{
            "verso" => row(%{"left" => "title"}),
            "recto" => row(%{"right" => "chapter"})
          },
          "footer" => number
        },
        "opening" => %{
          "header" => %{"verso" => row(%{}), "recto" => row(%{})},
          "footer" => number
        }
      }
    }
  end

  defp row(kinds), do: Map.new(@slots, &{&1, %{"kind" => Map.get(kinds, &1, "none")}})

  @doc """
  The book's templates, every slot present: what is stored and holds, over
  the defaults.
  """
  @spec read(Book.t()) :: t()
  def read(%Book{settings: settings}) do
    stored = dig(settings || %{}, ["layout", "masters"])

    masters =
      Map.new(defaults()["masters"], fn {master, areas} ->
        {master,
         Map.new(areas, fn {area, sides} ->
           {area,
            Map.new(sides, fn {side, slots} ->
              {side, Map.new(slots, &stored_slot(&1, stored, [master, area, side]))}
            end)}
         end)}
      end)

    %{"masters" => masters}
  end

  defp stored_slot({name, default}, stored, path) do
    with %{} <- stored,
         %{} = slot <- dig(stored, path ++ [name]),
         {:ok, slot} <- cast_slot(slot) do
      {name, slot}
    else
      _ -> {name, default}
    end
  end

  defp dig(map, path) do
    Enum.reduce_while(path, map, fn key, acc ->
      case acc do
        %{^key => value} -> {:cont, value}
        _ -> {:halt, nil}
      end
    end)
  end

  @doc """
  `layout` with one template changed to what its form sent: for each area,
  side and slot a `"kind"`, and a `"text"` where the kind is text. A slot the
  form did not send keeps what it had.

  `{:error, :layout_fields}` for a template, a kind or a text it cannot take.
  """
  @spec cast(t(), term(), term()) :: {:ok, t()} | {:error, :layout_fields}
  def cast(%{"masters" => masters} = layout, master, %{} = params) when master in @masters do
    paths = for area <- @areas, side <- @sides, slot <- @slots, do: [area, side, slot]

    paths
    |> Enum.reduce_while(masters[master], &cast_path(&1, &2, params))
    |> case do
      :error -> {:error, :layout_fields}
      template -> {:ok, %{layout | "masters" => Map.put(masters, master, template)}}
    end
  end

  def cast(_layout, _master, _params), do: {:error, :layout_fields}

  defp cast_path(path, template, params) do
    with sent when not is_nil(sent) <- dig(params, path),
         {:ok, slot} <- cast_slot(sent) do
      {:cont, put_in(template, path, slot)}
    else
      nil -> {:cont, template}
      :error -> {:halt, :error}
    end
  end

  defp cast_slot(%{"kind" => "text"} = slot) do
    text = Map.get(slot, "text", "")

    if is_binary(text) and String.valid?(text) and not String.contains?(text, <<0>>) and
         String.length(text) <= @max_text,
       do: {:ok, %{"kind" => "text", "text" => String.trim(text)}},
       else: :error
  end

  defp cast_slot(%{"kind" => kind}) when kind in @kinds, do: {:ok, %{"kind" => kind}}
  defp cast_slot(_slot), do: :error

  @doc """
  Stores the book's templates. Owner only. `layout` is one `read/1` or
  `cast/3` answered; it is checked again before it is written.
  """
  @spec put(Books.scope(), Book.t(), term()) ::
          {:ok, Book.t()} | {:error, :not_found | :unauthorized | :layout_fields}
  def put(scope, %Book{} = book, layout) do
    with {:ok, book} <- Books.fetch_book(scope, book.uuid),
         :ok <- Books.authorize(scope, book, :manage),
         {:ok, layout} <- checked(layout) do
      write(book, layout)
    end
  end

  defp checked(%{"masters" => %{} = masters}) do
    Enum.reduce_while(@masters, {:ok, defaults()}, fn master, {:ok, layout} ->
      case cast(layout, master, Map.get(masters, master, %{})) do
        {:ok, layout} -> {:cont, {:ok, layout}}
        error -> {:halt, error}
      end
    end)
  end

  defp checked(_layout), do: {:error, :layout_fields}

  # `settings` is shared with the properties page and the Formats tab. This
  # one key is written while the row is locked, so a stale copy of the book
  # cannot drop another key.
  defp write(book, layout) do
    repo().transaction(fn ->
      locked =
        repo().one(
          from(b in Book,
            where: b.uuid == ^book.uuid and is_nil(b.trashed_at),
            lock: "FOR UPDATE"
          )
        )

      if is_nil(locked) do
        repo().rollback(:not_found)
      else
        now = DateTime.utc_now()

        repo().update_all(
          from(b in Book,
            where: b.uuid == ^book.uuid,
            update: [
              set: [
                settings:
                  fragment(
                    "jsonb_set(coalesce(?, '{}'::jsonb), ARRAY['layout']::text[], ?, true)",
                    b.settings,
                    type(^layout, :map)
                  ),
                updated_at: ^now
              ]
            ]
          ),
          []
        )

        %{
          locked
          | settings: Map.put(locked.settings || %{}, "layout", layout),
            updated_at: now,
            role: book.role
        }
      end
    end)
  end
end
