# phoenix_kit_books

Book-writing module for [PhoenixKit](https://github.com/BeamLabEU/phoenix_kit).
Each book is a set of Markdown chapters stored in Postgres with full revision
history, edited in the admin and typeset to PDF with Typst.

**Status: early.** The module installs, appears on the admin Modules page and
adds a **Books** tab. You can create private books with their title-page,
copyright and catalogue data (in every language of the site), manage their
chapters and write in the Leaf editor. Each author has a private draft that
autosaves as they type and reopens where they left off. **Save draft** saves
immediately. Choose **Review changes** to compare with the latest revision,
edit the suggested change summary, then choose **Create revision** to add it
to the chapter history. Readers see the latest committed chapter.
**Appearance** in the editor sets your own font, text size, line spacing and
column width. The choice is yours alone and applies in every chapter.
The book outline supports chapters, prefaces, appendices, glossaries and other sections. Add a generated table of contents anywhere in the outline, choose its heading depth, and edit each item’s inclusion. Title and copyright items open their book properties for owners.

In **Book properties → Title page**, owners can select the languages they plan to translate the book into. An empty selection means no translations are planned. These choices are independent of the site language tabs for title-page and catalogue text. Chapter translation editing is planned.

The **Pages** tab typesets the book for one of its PDF formats and shows it a spread at a time: how the text
flows, where each chapter opens and how many pages a size comes to. Choose a format to see another size; click a
block to open the chapter it is in. Figures and galleries show the book's own images. The book's owner sets its **page templates** beside the spread:
what stands in the header and footer of a text page and of an opening page (page number, book title, chapter title,
authors or a text of their own), and its **text styles**: typeface (eight families, see below), size, line spacing, alignment, paragraphs,
hyphenation and how a chapter opens.

**Generate PDF**, on the Pages tab and beside each PDF format on the Formats tab, typesets the book and keeps the file
in the book's media, in the folder `Generated`. Every generation is kept, each a file of its own named after the book,
the format and the time; the Formats tab lists them with links to open one in the browser and to download it, and removing one is done in the Media tab.
An editor may generate; a viewer downloads.

History and diff pages and exports are not built yet. The design for what comes next is in
[`dev_docs/2026-11-28-design.md`](dev_docs/2026-11-28-design.md).

## Installation

Add the dependency to the host app's `mix.exs`:

```elixir
{:phoenix_kit_books, path: "../phoenix_kit_books"}
```

Run `mix deps.get`. PhoenixKit discovers the module on its own: there is no
config line and no route to add. Enable **Books** on the admin Modules page
and the tab appears in the sidebar at `/admin/books`.

Run `mix phoenix_kit.update` in the host and apply its generated migration before opening the editor. Books schema V6 adds outline types and contents settings. Existing chapters retain their order and are included by default.

Requires `phoenix_kit` `>= 3.13.0 and < 4.0.0` and `leaf` `~> 0.15`.

## Permissions

| Key | Meaning |
| --- | --- |
| `books` | May enter the module |
| `books.manage` | Create, trash and administer any book, regardless of membership |

## Development

```bash
mix deps.get
MIX_ENV=test mix test.setup   # once: creates phoenix_kit_books_test
mix test
mix precommit                 # before every commit
```

Tests that need PostgreSQL are skipped when no database is reachable.
`PGUSER`, `PGPASSWORD`, `PGHOST`, `PGDATABASE` and `PGPOOL` point the suite at
a different server.

To work against a local checkout of core, export `PHOENIX_KIT_PATH`:

```bash
PHOENIX_KIT_PATH=../phoenix_kit mix deps.get && PHOENIX_KIT_PATH=../phoenix_kit mix test
```

See [`AGENTS.md`](AGENTS.md) for conventions.

## License

MIT

## Fonts

A book is typeset in one of the families the module ships in `priv/fonts`, or one of the two Typst carries
(Libertinus Serif, New Computer Modern). The fonts of the server are never used, so a book looks the same wherever it
is typeset.

| Family | Kind | Licence |
| --- | --- | --- |
| EB Garamond | serif | SIL Open Font License 1.1 |
| Literata | serif | SIL Open Font License 1.1 |
| PT Serif | serif | SIL Open Font License 1.1 |
| Source Serif 4 | serif | SIL Open Font License 1.1 |
| PT Sans | sans-serif | SIL Open Font License 1.1 |
| Source Sans 3 | sans-serif | SIL Open Font License 1.1 |

The files are unmodified copies from [Google Fonts](https://github.com/google/fonts); each family's licence and
copyright notice is the `OFL.txt` in its directory. The module's own MIT licence does not cover them.
