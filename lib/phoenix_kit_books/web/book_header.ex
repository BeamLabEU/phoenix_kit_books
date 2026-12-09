defmodule PhoenixKitBooks.Web.BookHeader do
  @moduledoc """
  The one row every page of a book opens with: its tabs on the left, and on
  the right the book's language, its size and, for an owner, the way to its
  properties.

  The admin header carries the tab name, with the book's title as a crumb.
  The subtitle and authors stay in its properties: this row is the tabs and
  the size line, so it costs the page one line and is the same on every tab.
  """
  use Phoenix.Component
  use Gettext, backend: PhoenixKitBooks.Gettext

  import PhoenixKitWeb.Components.Core.Icon

  alias PhoenixKitBooks.{Books, Paths}

  attr(:book, :map, required: true, doc: "the book, with the caller's role")

  attr(:chapters, :list,
    required: true,
    doc: "the outline, as `Chapters.list_chapters/2` gives it"
  )

  attr(:active, :atom, required: true, values: [:outline, :cover, :media, :formats, :pages])

  def book_header(assigns) do
    assigns =
      assign(assigns,
        chapter_count: Enum.count(assigns.chapters, &(&1.kind == "chapter")),
        word_count: Enum.reduce(assigns.chapters, 0, &(&1.word_count + &2))
      )

    ~H"""
    <header
      id="book-header"
      class="flex flex-wrap items-center justify-between gap-x-6 gap-y-2 border-b border-base-300"
    >
      <nav id="book-tabs" role="tablist" class="tabs tabs-border -mb-px">
        <.link
          :for={
            {key, label, path} <- [
              {:outline, gettext("Book outline"), Paths.book(@book.uuid)},
              {:cover, gettext("Cover"), Paths.cover(@book.uuid)},
              {:media, gettext("Media"), Paths.media(@book.uuid)},
              {:formats, gettext("Formats"), Paths.formats(@book.uuid)},
              {:pages, gettext("Pages"), Paths.pages(@book.uuid)}
            ]
          }
          navigate={path}
          role="tab"
          aria-selected={to_string(key == @active)}
          class={["tab", key == @active && "tab-active"]}
        >
          {label}
        </.link>
      </nav>
      <div
        id="book-summary"
        class="flex flex-wrap items-center gap-3 pb-1 text-sm text-base-content/70"
      >
        <span class="badge badge-ghost badge-sm">{@book.language}</span>
        <span>{ngettext("%{count} chapter", "%{count} chapters", @chapter_count)}</span>
        <span>{ngettext("%{count} word", "%{count} words", @word_count)}</span>
        <.link
          :if={Books.can?(@book.role, :manage)}
          id="book-properties"
          navigate={Paths.properties(@book.uuid)}
          class="btn btn-ghost btn-xs"
        >
          <.icon name="hero-adjustments-horizontal" class="w-4 h-4" /> {gettext("Properties")}
        </.link>
      </div>
    </header>
    """
  end
end
