# AGENTS.md

Guidance for AI agents working on `phoenix_kit_books`.

## Overview

A PhoenixKit plugin module for writing and publishing books: each book is a set of Markdown chapters stored in Postgres with full revision history, edited in the admin and typeset to PDF. Today it has the storage layer (books with private membership, an outline of chapters and generated pages, private drafts, revisions, block IDs, prose diffs) and nine pages: the books list, a book's outline, the book's cover, the book's media, the book's formats, the book's pages (the book typeset for one PDF format and shown a spread at a time), the book's properties (also the form a new book is made with), a dedicated gallery editor and the chapter editor (Leaf, with a review of the draft's changes before a revision is made). A history page and a PDF download do not exist yet. The design it grows into is `dev_docs/2026-11-28-design.md`; read it before adding a feature, and treat it as a plan, not as a description of the code.

- **Depends on:** `phoenix_kit` `>= 3.13.0 and < 4.0.0` (Hex), `leaf` `~> 0.15` (the chapter editor; core loads its browser half), `typst` `~> 0.4.6` (the typesetter: Typst as a precompiled NIF, reached only through `PhoenixKitBooks.Typesetter`), `phoenix_live_view` `~> 1.1` and `gettext` `~> 1.0` (the module's own backend). No sibling `phoenix_kit_*` deps. `rustler` is an optional dep so MDEx's Rust NIF can build from source where no precompiled NIF fits (the same escape hatch core carries).
- **Consumed by:** nothing.
- **Admin surface:** one sidebar tab, `/admin/books`, in the `:admin_modules` group at priority 660, and eight hidden sub-pages: `/admin/books/:uuid`, `/admin/books/:uuid/cover`, `/admin/books/:uuid/media`, `/admin/books/:uuid/formats`, `/admin/books/:uuid/pages`, `/admin/books/:uuid/properties`, `/admin/books/:uuid/chapters/:chapter` and `/admin/books/:uuid/galleries/:gallery`.
- **Module key** `"books"`; settings prefix `books_` (one key today: `books_enabled`).

## What this module does NOT do

- **No history page yet.** The only diff shown is the editor's review of a draft against the committed chapter; `Chapters.list_revisions/2`, `restore_revision/5` and `diff/3` are called by tests only. No git (git is a later export, not the store).
- **The Pages tab edits page templates and text styles, for the whole book.** The owner sets what stands in the header and footer of a text page and of an opening page (`PhoenixKitBooks.Layout`), and how the text is set (`PhoenixKitBooks.Styles`): there is no template or style per format, no free placement, front matter is numbered like the body, and no per-block layout settings yet. The typefaces offered are `Styles.fonts/0`: an author cannot bring a font of their own yet.
- **No editing lock and no live co-editing.** Two people may open one chapter; each author autosaves a private draft, and a stale revision review must be repeated. `Leaf.Collab` is not wired.
- **The book outline** supports chapters, prefaces, appendices, glossaries, sections and generated pages. Title and copyright items use book properties. Gallery items preview an ordered set of images in one of four page layouts; a gallery may leave its title off the typeset page (`"title" => false`), where it stays a heading the contents and the running header read. Its images stand in a frame: a share of the page (`"width"`, `"height"`: names from `Galleries.sizes/0`) placed by `"vertical"` and `"horizontal"`, cut into the layout's cells; an image's own `"position"` is the side of its cell it is held to, fitted or cropped. Captions and credits are each shown or not, and set by `"caption_place"`, `"caption_align"`, `"caption_size"`, `"caption_style"` and `"credit_line"`; every choice and switch of the page is listed in `Galleries.choices/0` and `switches/0`, and the layout form sends them all. A full-page gallery (`"full_page" => true`) sets each of its pages without margin, header or footer; `Galleries.drawn/1` is what both the typeset page and the preview read, so the frame, title and caption position it overrides are kept in the data. In a file for a printer it runs into the format's bleed: an image that fills its cell reaches the larger page's edge, a fitted one and a caption stay on the trimmed page, and the cuts between the images stay where they are on it. These are names, as a text style's are: `Typst.Document` and the editor's preview each decide what one comes to. The contents preview uses committed headings and per-item inclusion. Parts, print pagination and editions are planned.
- **A book's media** is one hidden PhoenixKit Storage library per book (slug `books-<uuid>`), made the first time a member who may write opens the Media tab or a gallery's picker. Both are core's `MediaBrowser` with `library_uuid`: the Media tab the whole browser (`readonly` for a viewer), the gallery's Add images a `picker` locked to images. Core checks nobody's book role for a hidden library, so the page decides who gets a browser and whether it is `readonly`. Each gallery holds its own ordered file references, captions, credits, alt text and layout. Removing an image from a gallery keeps it in the library. A file a live gallery uses is not trashed or deleted from either browser: both name `Galleries.RemovalGuard` in `removal_guard`, and core lists the galleries instead (it replaces a guard the host configured, for these browsers only). The guard stands in the browser's events alone; core's trash pruning and anything outside the browser do not ask it. Leaf's image and video buttons insert by URL only.
- **An image in a chapter is a figure block**: a `<Figure file="…" place="…" alt="…" credit="…">caption</Figure>` tag standing as a block of the text, so its caption, image and placement belong to that revision of the chapter. The editor's Figure button adds one from the book's library and edits a selected one. Only the Pages tab draws a placement, galleries do not use the block, and the removal guard does not read chapter text. The design is `dev_docs/2026-12-03-figures.md`.
- **A book's cover** is artwork the author brings, kept in `settings["cover"]` and read through `Covers.read/1`: two images (front and back) with a spine this module sets between them (a colour, and the title and author from 79 pages), or one image from the back over the spine to the front. No cover is designed here. The page a printer takes is a PDF format's: `Covers.geometry/2` measures it from the format's trimmed page, its paper and the number of pages the book has in it (`Pages.count/2`), `Typst.Cover` writes it, and `Editions.generate_cover/4` keeps it beside the format's other files with `"part"` (`cover`, or `template` for the guides alone). The Cover tab draws it with its guides for a chosen format; `Preflight` questions a cover without artwork, a coarse image and one image drawn for another spine. The numbers are KDP's paperback ones, named in `Covers`' moduledoc; a hardcover's case is not made. The books list shows the front beside a title through `Covers.front/2` (the front image, or the right-hand side of the one image, cropped by the page's CSS); the EPUB and the web edition will ask the same function, and need the exact share of the one image that is the front, which it does not answer yet. A cover's images are held by the removal guard like a gallery's.
- **A book's formats** are the unit system its lengths are shown in and a list of outputs: any number of PDFs (page size, orientation, facing pages, margins, bleed), one EPUB and one web edition. The Pages tab typesets a PDF format's size, facing pages and margins, and shows the trimmed page; a generated PDF also has the format's bleed (`Document.source/4` with `bleed: true`, which only `Pages.pdf/2` asks for): the page is larger on each side that has one and the text stands where it does on the trimmed page. Typst writes no trim or bleed box into the file. A format for a printer (`"print" => true`) is set without bookmarks, links and transparency: `Typst.Document` writes the rules (a mark is a link too, and stays), a caption over an image gets a solid band, and `Pages.pdf/2` hands over each image through `PhoenixKitBooks.Opaque`, which flattens one that may be transparent onto white as a JPEG with core's `ImageProcessor` (ImageMagick) and leaves it as it was where that fails. `Typesetter.Nif.pdf/3` makes a PDF to a named standard; the tests use PDF/A-1b to prove nothing transparent is left. A PDF format also names the printer it is checked for (`"printer"`: `none` or `kdp`) and its ink and paper (`"paper"`). `PhoenixKitBooks.Preflight.check/2` typesets the book and answers findings (`:error` or `:warning`, a check's name and its numbers, lengths in micrometres); the Formats page's Check button shows them, in words it owns. The rules are `Preflight.findings/2`, a pure function over the settings and the facts read from the pages, with the printer's numbers and where they were read in the moduledoc: a new printer is a name in `Formats`, a clause of `findings/2` and a label. An image's printed size comes from `Pages.survey/2`, which typesets with `probes: true` (each image in a link that names it) and reads the rectangles, as marks are read; its pixels come from `Galleries.image_sizes/3`. Generating a file for a format that names a printer runs the check after it, and the page says so when the report has an error; the file is kept all the same. The check stores nothing: a report lives in the page's assigns. Nothing reads the EPUB and web settings yet, and a figure's placement does not read a format.
- **No route module, no supervised processes, no Oban queue, no JS bundle.** `route_module/0`, `children/0`, `oban_queues/0` and `js_sources/0` stay at their defaults until a feature needs them.
- **No invitations.** The only membership row ever written is the creator's `owner` row.
- **The `books.manage` sub-permission is checked in one place**, `Books.manager?/1`. It makes its holder owner of every book.

## Commands

```bash
mix deps.get
MIX_ENV=test mix test.setup  # once; DB-backed tests are tagged :integration and auto-skip without it
mix test
mix precommit                # compile --warnings-as-errors + format + credo --strict + dialyzer; run before every commit
```

`phoenix_kit*` deps resolve from Hex. To run against a local checkout, export
`<APP>_PATH` (the dep's app name upper-cased plus `_PATH`); `pk_dep/3` in
`mix.exs` swaps the Hex pin for a `path:` dep at resolve time. Unset means the
Hex pin, so `mix hex.publish` is unaffected. Never commit a hand-edited `path:` tuple.

```bash
PHOENIX_KIT_PATH=../phoenix_kit mix deps.get && PHOENIX_KIT_PATH=../phoenix_kit mix test
```

Repo-local aliases:

- `mix quality` — `format` + `credo --strict` + `dialyzer` (applies formatting). `mix format` also formats HEEx inside `~H` (`Phoenix.LiveView.HTMLFormatter` in `.formatter.exs`).
- `mix quality.ci` — `format --check-formatted` + `credo --strict` + `dialyzer`: it checks formatting rather than applying it, so run `mix format` first.
- `mix test.setup` / `mix test.reset` — create, or drop and recreate, the test database.

## Conventions

- **Module key** is `"books"` and identical in `module_key/0`, `permission_metadata/0`'s `:key`, each tab's `:permission`, and the settings prefix. Core validates the permission key against `module_key/0` at startup.
- **The core floor is what the code may use.** Every core function, component, attribute and slot called here must exist at the `phoenix_kit` floor in `mix.exs`. Using anything newer means raising the floor in the same change — an undeclared attribute or slot crashes a host on an older core at render, not at compile.
- **Tab ids** are atoms prefixed `:admin_books`, unique across every installed module. **URL path segments use hyphens, never underscores**; a test asserts it.
- **Never hardcode a path.** Every `href`, `navigate`, `patch` and `redirect` goes through `PhoenixKitBooks.Paths`, which wraps `PhoenixKit.Utils.Routes.path/1` so the host's URL prefix and locale segment are applied.
- **Routing** is `live_view:` on each tab; core generates the route inside `live_session :phoenix_kit_admin`. A sub-page that should not appear in the sidebar is a further tab with `parent: :admin_books`, `visible: false` and, where needed, dynamic segments in `path` (`"books/:uuid"`). A controller route (a PDF download, for one) cannot be a tab: it needs a `route_module/0`, and goes in that module's `generate/1`, never in `admin_routes/0`, which accepts `live` only. Never hand-register a plugin route in a host app's `router.ex`.
- **LiveView macro.** Pages use `use PhoenixKitWeb, :live_view`, which imports core components, layout config and HTML helpers. Admin LiveViews never wrap their template in `LayoutWrapper` — core applies the admin layout.
- **Gettext** is the module's own backend, `PhoenixKitBooks.Gettext`, with its catalogue in `priv/gettext` (`default.pot` plus `en`, `et`, `ru`). Every file adds `use Gettext, backend: PhoenixKitBooks.Gettext` — **after** `use PhoenixKitWeb, :live_view`, because the later `use` decides which backend the macros call — and uses the macro form with a literal msgid. Never the runtime form `Gettext.gettext(Backend, "…")`: the extractor cannot see it.
  - **One sentence is one msgid**, placeholders included.
  - **Labels declared as data** — tab labels and the permission and sub-permission labels — carry `gettext_backend:` / `gettext_domain:` and are pinned for the extractor by `translatable_labels/0`. Add or rename one and that list changes with it; a test compares the two.
  - After adding or changing a string: `mix gettext.extract --merge`, fill the new `msgstr` in `et` and `ru` (`en` stays empty), and clear every `#, fuzzy` the merge produced. A test asks the backend for every msgid in `default.pot` in both locales.
- **The admin header is built from assigns.** `page_title` is this page only; a sub-page also sets `page_section` (+ `page_section_path`) to the module and `page_crumbs` to the levels in between. A title never carries its own trail or a module prefix.
- **UI.** The page-root `<div>` gets spacing only (`flex flex-col px-4 py-6 gap-6`): no `container`, no page-level `max-w-*`, no in-body `<h1>` — the admin layout owns width and the page header. Reach for a core component (`<.empty_state>`, `<.table_default>`, `<.input>`, `<.simple_form>`) before raw markup. Every form with `phx-change` or `phx-submit` has a unique `id`. daisyUI is version 5: no `btn-group`, `label-text` or `*-bordered` classes.
- **An event payload is client input.** Handlers validate ids and fields against server-side state and re-check any permission the template used to hide a control.
- **JS hooks ship as a prebuilt bundle declared by `js_sources/0`**, never from an inline `<script>`. Prefer a core hook first.
- **Content-Security-Policy.** The module works under a nonce-only policy: an inline `<style>` / `<script>` carries `PhoenixKitBooks.Web.CSP.nonce/1`, and there are no inline event handlers (`onclick=` …). `Web.CSP` feature-detects core's `PhoenixKitWeb.CSP`, which is newer than the floor; never call core's module directly. `test/csp_inline_tags_test.exs` enforces it.
- **`enabled?/0` must never raise.** It reads a DB-backed setting, so it rescues any exception and catches `:exit`, answering `false`.
- **Activity logging** goes through `PhoenixKitBooks.Web.Activity.log/5`, called by the LiveView after the context call succeeded; the contexts stay free of sockets. Actions are `resource.verb` (`book.created`, `chapter.trashed`). `metadata` carries identifiers and counts only: never a title, never text.
- **Keep the core pin in the compound form** (`>= 3.13.0 and < 4.0.0`). A three-segment `~> 3.13.0` locks out every later core minor for hosts. `test/core_pin_conformance_test.exs` fails the build on a narrowed pin and on a committed `path:` dep.
- **Dev documents** live in `dev_docs/`, dated `YYYY-MM-DD-<name>.md`; undated guides in `dev_docs/guides/`. `docs/` belongs to the doc generation workflow — write nothing there by hand.
- **Block matching is tuned against a corpus.** `test/phoenix_kit_books/blocks_corpus_test.exs` holds realistic edits with the IDs each must keep. A change to `Blocks.attach/3`, `similarity/2` or the threshold adds its case there first; a test fails when the default threshold leaves the range the corpus accepts.
- **Access is decided in the contexts.** `Books` and `Chapters` take the caller's scope and check the role against the database on every write; a LiveView never trusts a role it cached. A book the caller may not open is `{:error, :not_found}`, never `:unauthorized`, so its existence does not leak.
- **Text enters a chapter only through `Chapters.save_chapter/5` or `restore_revision/5`**; the editor reaches the first through `Drafts.commit/6`. `content`, `revision` and `word_count` are never cast. A save carries the revision the editor loaded; the check is in the `UPDATE`'s `WHERE`, and a mismatch is `{:error, :stale}`.
- **A figure is written and read only through `PhoenixKitBooks.Figures`.** Its attributes are escaped by `build/1`, an attribute or placement it does not know is kept, and a new placement is a name in `places/0` with a label in the editor: no migration. A file UUID from a tag or from the picker is client input, checked against the book's library (`Galleries.library_images/3`) before it gets a signed address or goes into a figure.
- **A manuscript never becomes Typst code.** Chapter text reaches Typst only through `Typst.Emitter`: prose through `text/1`, which escapes every character Typst's markup reads, and anything in a code position (a link's address, a code block) through `string/1`. A new node type is emitted with those two and nothing else, and a call written into markup ends with `;` so the text after it cannot continue it. `emitter_test.exs` typesets hostile text; add the new case there.
- **Typst is called only through `PhoenixKitBooks.Typesetter`.** The Hex package runs its input through EEx and resolves files against a root directory; `Typesetter.Nif` neutralises the first and gives an empty directory for the second. Calling `Typst.render_to_*` anywhere else reopens both.
- **A document reads only the image files it is handed.** `Pages` asks `Galleries.read_images/3` for the files a book's figures and galleries name, which answers for the book's own library only, and passes them to the typesetter as assets under `<uuid>.<ext>`; the name in the source is written by `Typst.Document`, never taken from a manuscript. SVG files are not handed over.
- **A page template is data, never Typst code.** `Layout` keeps, per kind of page, area, side and slot, one of a fixed list of kinds (and a text for the kind `text`); `Typst.Document` writes the code for each kind, and the text goes through `Emitter.text/1`. A blank page left by a turn to a right-hand page gets neither: `pkb-turn` marks the pages either side of the turn and `pkb-furniture` leaves a page between two marks empty. A new kind is a name in `Layout.kinds/0`, a clause of `slot/1` in `Typst.Document` and a label on the Pages tab: no migration. The templates live in the book's `settings["layout"]`, written under the row lock like `units`.
- **A text style is a name, not a measurement.** `Styles` keeps each option as a choice from a short list or a switch (`"leading" => "loose"`); what a name comes to is decided where the text is set, today in `Typst.Document` and later as CSS for the EPUB and the web edition, so the two cannot drift apart in the data. A new option is a default and a list in `Styles`, a clause in `Typst.Document` and a label on the Pages tab: no migration. A new choice must typeset: `document_test.exs` typesets every choice of every option.
- **A book is set only in fonts the module ships or Typst carries.** `priv/fonts/<family>/` holds a family's files as Google Fonts publishes them and its `OFL.txt`; `Typesetter.Nif` gives Typst that directory and never the host's fonts, so a book does not reflow on another server. A family must be under an open licence that allows redistribution and embedding, and have Latin and Cyrillic, italic and bold (variable files work). Adding one: its directory, its name in `Styles` (`@serif` or `@sans`). `styles_test.exs` fails for a name Typst cannot find, because Typst itself only falls back in silence. The fonts are most of the package's size (about 10 MB unpacked): mind Hex's limit before adding many.
- **A generated file is recorded by the file itself.** `Editions.generate/3` stores the PDF in the book's Storage library with `dedup: false` (each generation is its own row), puts it in the root folder `Generated`, and writes `metadata["books_edition"]` (`format_uuid`, `format_name`, `pages`) through `Storage.update_file_metadata/2`. `Editions.list/2` reads the library's live files carrying that key: no table of this module knows a format was generated, so trashing the file in Media is all it takes to remove it, and a format that is deleted leaves its files in Media. Do not add a pointer to the file on the format row. Downloads are core's signed file route with `private: true` and `?dl=1`; this module serves no file. Core queues a thumbnail job for the PDF through Oban.
- **A context's own map in a book's `settings` is written with `Books.put_setting/3`** (`"layout"`, `"styles"`), after the context checked who is asking: it writes the one key under the row lock.
- **`layout` is a reserved LiveView assign.** The Pages tab keeps the templates in `templates`.
- **A typeset page knows its blocks through marks.** `Typst.Document` with `marks: true` wraps every block, and every outline item's opening, in a link whose address is the mark prefix and the ID; `Pages.page/2` reads the rectangles Typst drew for them and removes every link from the image. A show rule on `link` that returns the body (`it => it.body`) removes the marks with it. A mark's ID in an event is client input: it is looked up with `Pages.target/2`.
- **A length is whole micrometres**, shown and typed through `PhoenixKitBooks.Units` in the book's unit system (`settings["units"]`, `metric` or `us`). A form parses with `Units.parse/3`, which keeps the stored value when the text is what that value is shown as, so a length shown rounded in the other system does not drift on every save.
- **A format's options live in its `settings` map and are read through `Formats.settings/1`**, the stored ones over the kind's defaults. A new option is a default and a cast in `Formats`, with a label on the page: no migration. A field a form did not send keeps what the format had, so a section switched off in the form is not rendered.
- **A generated page holds no text.** `contents`, `title_page` and `copyright_page` items are built from the outline and the book's properties; `Chapter.writable/1` refuses them (`{:error, :generated_page}`) in `Drafts` and in `save_chapter/5`, and an item never changes between a written and a generated kind.
- **Whatever changes the outline's order or membership runs under the book's order lock.** Create, trash, restore, reorder and move go through `with_order_lock/3` in `Chapters` (a transaction-scoped Postgres advisory lock) and read the order inside it. Saving text does not take it.
- **List functions leave out text.** `list_chapters/2` and `list_revisions/2` return structs whose `content` is `nil`; fetch one row to read it.
- **Errors reach the user through `Errors.message/1`.** A new `{:error, atom}` gets a clause there, with its `et` and `ru` translations.
- **No `Ecto.Multi`.** Dialyzer on this toolchain rejects its opaque type; use `repo().transaction(fn -> … end)` with `rollback/1`.
- **A book's text is shown through `Book.text_in/3`** (`title_in/2` for the title), never the bare field, wherever a person reads it: it picks the translation for the language the page is viewed in (`BookForm.viewing_language/0`) and falls back to the main text. Contributors are read with `Book.contributors_in/2`. Chapter titles and text have no translations.
- **A new translatable text** is a column in a new migration step, a field in the schema's `@short_texts` or `@long_texts`, and a `<.text>` in the properties page; `Book.translatable_fields/0` then carries it to the form's merge.
- **Translations live in `data`, not `settings`.** Core's multilang form restructures the whole map it writes to. The properties page calls `mount_multilang`, keeps the changeset in assigns beside the form, and passes params through `BookForm.params/3` before the context.
- **`"new"` stands where a book's UUID goes** in `books/new/properties` (`Paths.new_book/0`), so creating needs no route that could shadow `books/:uuid`.
- **A person's own preference lives in their `custom_fields`**, under a key prefixed `books_` (`books_writing_appearance` today), written with core's `Auth.merge_user_custom_fields/3` and `ensure_definitions: false, broadcast: false` — never `update_user_custom_fields/3`, which replaces the whole map. It is read from the database, not from the scope's user, and every value is cast against a fixed list before it is stored or shown. No book role is checked: it is theirs, not the book's.
- **Soft delete is `trashed_at`** on books and chapters; live queries filter `is_nil(trashed_at)`.

### Landmines

- **A plugin route hand-written in the host router** loses the admin layout and crashes navigation with "navigate event failed because you are redirecting across live_sessions". Fix: `live_view:` on a tab, or a route module.
- **Flash assertions after a click event return nothing** unless the test layout renders flashes. `PhoenixKitBooks.Test.Layouts.app/1` renders them deliberately — do not simplify it away.
- **A LiveView that hosts Leaf must match every message Leaf sends.** Leaf sends `{:leaf_mode_changed, …}` and others to the page; an unmatched `handle_info` takes the page down with the author's unsaved text. `ChapterLive` ends with a catch-all for `{atom, %{editor_id: _}}`.
- **A two-language test turns the Languages module on in its `setup`** (`Languages.enable_system()` then `add_language("et")`); the sandbox rolls it back. The tab switch is debounced, so a test sends `{:__multilang_apply_lang__, lang}` to the view after the click (`book_properties_live_test.exs`).
- **A field that is not rendered is not submitted, and the changeset is rebuilt from the book on every event.** A section of the properties form that is hidden with `:if` would lose what was typed in it; sections are hidden with a class instead.
- **A page that renders core's `MediaBrowser`** uses `MediaBrowser.Embed` (uploads live on the page's socket), matches the picker's three messages before Embed's fallback, calls `MediaBrowser.unregister_browser/1` when it stops rendering one, and in tests needs a real user row in the scope (`fake_scope(user: user_fixture())`): the browser reads the person's preferences.
- **Two typeset pages in one HTML document share element IDs** unless each is prefixed: Typst names a glyph by its shape. `Pages.page/2` prefixes every ID and reference with the page number; LiveView's tests raise on a duplicate.
- **Two forms of the same schema on one page produce duplicate input ids**, which LiveView rejects. Give the second its own prefix: `to_form(changeset, id: "rename-chapter")`.
- **Integration tests hang and fail as pool timeouts** when the Postgres role does not exist. `config/test.exs` defaults `PGUSER` to `postgres`; export `PGUSER=<role>` where the superuser has another name.

## Architecture

A `PhoenixKit.Module` implementation, discovered from its `.beam` marker at host startup. It depends on the host PhoenixKit app for Repo, Endpoint and Settings; it has no supervision tree, endpoint or router of its own.

```
lib/phoenix_kit_books.ex              # PhoenixKit.Module implementation
lib/phoenix_kit_books/
├── blocks.ex                         # Split a chapter into blocks; keep block IDs across edits
├── blocks/block.ex                   # %Block{id, text, type}
├── diff.ex                           # Chapter diff: by block, then by word
├── diff/change.ex                    # %Change{op, id, old, new, moved, words}
├── books.ex                          # Context: books, membership, access checks
├── chapters.ex                       # Context: outline items, saving, revisions, history
├── drafts.ex                         # Context: one private working copy per author and chapter
├── galleries.ex                      # The book's private Storage library, gallery placements and page layouts
├── galleries/removal_guard.ex        # Tells core's media browser which galleries use a file
├── covers.ex                         # A book's cover: its artwork, the page's geometry and its typesetting
├── formats.ex                        # Context: the outputs a book is made in and its unit system
├── units.ex                          # Lengths: micrometres ↔ millimetres or inches
├── figures.ex                        # The figure block: build, parse and check a <Figure> tag
├── preflight.ex                      # A check of a book against what a printer takes
├── opaque.ex                         # An image without transparency, for a printer's file
├── typesetter.ex                     # Behaviour: Typst source → SVG pages or a PDF
├── typesetter/nif.ex                 # The default adapter: the Hex typst package
├── typst/emitter.ex                  # A chapter's Markdown → Typst markup, block by block
├── typst/cover.ex                    # A cover as one Typst page
├── typst/document.ex                 # A whole book as one Typst document for a PDF format
├── pages.ex                          # A typeset book: page images and where each block stands
├── layout.ex                         # Page templates: what stands in a page's header and footer
├── editions.ex                       # Generated files: a format made into a PDF, kept in the book's library
├── styles.ex                         # Text styles: type, paragraphs and chapter openings, as named choices
├── errors.ex                         # Error reason → translated sentence
├── events.ex                         # PubSub: one topic per book
├── gettext.ex                        # The module's own Gettext backend
├── migrations.ex                     # Versioned migration coordinator (V8)
├── schemas/                          # Book, Member, Chapter, Draft, ChapterRevision, Format
├── paths.ex                          # Path helpers over PhoenixKit.Utils.Routes.path/1
└── web/
    ├── activity.ex                   # Activity entry for what a person did on a page
    ├── book_form.ex                  # Where a form's texts and names go, per language
    ├── book_properties_live.ex       # A book's properties; also the New book form
    ├── books_live.ex                 # Landing page: the books list and its trash
    ├── book_live.ex                  # One book: its outline (add, edit, reorder, trash) and generated-page previews
    ├── book_media_live.ex            # One book's media: core's media browser over its private library
    ├── book_formats_live.ex          # One book's formats: units, PDFs, EPUB and web edition settings
    ├── book_cover_live.ex            # One book's cover: its artwork, and the page drawn for a format with guides
    ├── book_pages_live.ex            # One book's pages: the typeset book, a spread at a time
    ├── book_header.ex                # The row a book's pages share: tabs, language, size, Properties
    ├── chapter_live.ex               # The chapter editor: Leaf, the autosaved draft and the revision review
    ├── gallery_live.ex               # Dedicated gallery editor: core's image picker, draggable images, paginated preview
    ├── csp.ex                        # Feature-detecting door to core's CSP nonces
    └── writing_appearance.ex         # One person's editor font, size, line spacing and column width
priv/gettext/                         # default.pot + en, et, ru catalogues
dev_docs/                             # Design document and guides
```

- **`PhoenixKitBooks`** — required callbacks plus `version/0`, `permission_metadata/0`, `admin_tabs/0`, `migration_module/0`, `css_sources/0`; `translatable_labels/0` and `manage_permission/0` are its own helpers.
- **`PhoenixKitBooks.Books`** — `list_books/2`, `fetch_book/3`, `create_book/2`, `update_book/3`, `put_setting/3` (one key of `settings`, for `Layout` and `Styles`), `trash_book/2`, `restore_book/2`; access through `role/2`, `can?/2`, `authorize/3`, `manager?/1`. Every function takes the scope.
- **`PhoenixKitBooks.Chapters`** — `list_chapters/2` and `list_revisions/2` (both without text), `read_outline/1` (the live outline with text, for typesetting), `fetch_chapter/3`, `markdown/1`, `contents_headings/3`, `change_chapter/2`, `create_chapter/3`, `rename_chapter/4` (every outline property, not the title alone), `reorder_chapters/3`, `move_chapter/4`, `trash_chapter/3`, `restore_chapter/3`, `validate_text/1`, `save_chapter/5`, `restore_revision/5`, `fetch_revision/2`, `diff/3`.
- **`PhoenixKitBooks.Drafts`** — `open/3` (the stored draft, or an unsaved one holding the committed text), `save/5`, `commit/6` (draft → revision, draft deleted, one transaction). Each takes the scope and the draft the page holds; a draft that moved on is `{:error, :draft_changed}`.
- **`Schemas.Chapter`** — besides `changeset/2`: `kinds/0`, `generated?/1`, `writable/1`, `included?/1`, `label/1`, `editable_kinds/1`.
- **`PhoenixKitBooks.Errors`** — `message/1`, `for_log/1`.
- **`PhoenixKitBooks.Blocks`** — `parse/1` (stored Markdown → blocks, IDs read from `<!--b:uuid-->` marker lines), `to_markdown/1` (what the editor gets), `attach/3` (edited Markdown → blocks carrying the old IDs), `dump/1` (blocks → stored Markdown), `character_count/1`, `similarity/2`. Block text is sliced from the source by line, never re-rendered.
- **`PhoenixKitBooks.Figures`** — `tag/0`, `places/0`, `parse/1` (text that is exactly one figure → `%Figures{}`), `build/1`, `cast/2` (a details form's fields), `files/1` (the files a text's figures use), `prose/1` (a text without the tags, captions kept). No database.
- **`PhoenixKitBooks.Formats`** — `kinds/0`, `sizes/0`, `choices/2`, `list/1`, `fetch/2`, `units/1`, `set_units/3`, `defaults/2`, `settings/1`, `page_size/1` (a PDF's page, turned by its orientation), `form/3` (settings as a form shows them), `create/4`, `update/4`, `delete/3`. Writes are owner only and answer `{:error, {:format_fields, [field]}}` for what they refuse.
- **`PhoenixKitBooks.Typesetter`** — `svg/2`, `pdf/2` (source and the files it may read, by name), through the adapter in `config :phoenix_kit_books, typesetter:` (default `Typesetter.Nif`). An error is `{:error, {:typeset, message}}`.
- **`PhoenixKitBooks.Typst.Emitter`** — `chapter/2` (blocks → markup, each block in `#pkb-block("<id>")[…]`), `text/1`, `string/1`. The chapter is parsed once, whole, so a reference link and a footnote find their definitions in another block.
- **`PhoenixKitBooks.Typst.Document`** — `source/4` (book, PDF format, outline items with text → `{source, targets}`), `mark_prefix/0`. The page comes from the format; the look is built in; generated pages come from the book's properties and Typst's own outline.
- **`PhoenixKitBooks.Pages`** — `typeset/2` (committed text only), `page/2` (one page's inline SVG and marks), `spread/2`, `target/2`, `pdf/2`. Page images are kept compressed. The screen gets an image's `medium` variant, a PDF its original; if Typst refuses the document with its images, it is typeset once more without them.
- **`PhoenixKitBooks.Layout`** — `masters/0`, `areas/0`, `sides/0`, `slots/0`, `kinds/0`, `defaults/0`, `read/1` (the book's templates over the defaults, every slot present), `cast/3` (one template with what its form sent), `put/3` (owner only; checked again before it is written).
- **`PhoenixKitBooks.Styles`** — `options/0`, `choices/1`, `switch?/1`, `defaults/0`, `read/1` (the book's styles over the defaults), `cast/2` (what a form sent; `{:error, {:style_fields, [option]}}`), `put/3` (owner only; checked again, unknown keys dropped).
- **`PhoenixKitBooks.Editions`** — `generate/3` (a PDF format typeset and kept as a file; needs `:write`), `list/2` (the book's generated files, newest first, each with a signed download URL), `folder_name/0`.
- **`PhoenixKitBooks.Units`** — `systems/0`, `cast/1`, `abbreviation/1`, `show/2`, `parse/2`, `parse/3`.
- **`PhoenixKitBooks.Diff`** — `chapters/2` (two Markdown strings → `[%Change{}]`), `words/2`, `changed?/1`.
- **`PhoenixKitBooks.Paths`** — `index/0`, `book/1`, `outline_item/2`, `properties/2`, `property_section/2`, `new_book/0`, `media/1`, `formats/1`, `pages/2`, `gallery/2`, `chapter/2`.
- **`PhoenixKitBooks.Events`** — `subscribe/1`, `chapter_saved/3`, `book_changed/1`, `own?/1`.
- **`Web.BooksLive`** — the caller's books (every book for a manager who asks) and the trash view.
- **`PhoenixKitBooks.Galleries`** — `library/3` (the book's library; `create: true` makes it for a writer), `library_images/3`, `read_images/3` (the bytes of the book's own images, for typesetting), `settings/1`, `pages/1`, `update/4` (every gallery change, checked against the book's library and the gallery the page holds).
- **`Web.BookMediaLive`** — the Media tab: the browser with URL sync (`?folder=` …), read-only for a viewer, an empty state while the book has no library.
- **`Web.BookFormatsLive`** — the Formats tab: the units select and the list of formats, added and edited in one dialog whose form is kept as the text the browser sent. Members see it; only the owner gets controls, and every event is checked again in `Formats`.
- **`Web.BookPagesLive`** — the Pages tab: typesets in a task (`start_async`) on opening, on choosing another PDF format and on any change to the book; `?format=` and `?page=` name what is shown. A block's rectangle leads to its outline item. Every member sees it. The owner also gets two panels beside the spread, page templates and text styles: a change is stored through `Layout` or `Styles`, logged as `book.layout_changed` or `book.styles_changed` and typeset at once.
- **`Web.BookPropertiesLive`** — one form in three sections (title page, copyright page, discovery), all always in the page with two hidden, so one Save sends every field; `?section=` opens one of them. The contributors being edited are an assign of their own, merged with what the form sends. Translation languages are picked with core's `SearchPicker` and stored in `settings["translation_languages"]`. Owner only.
- **`Web.BookLive`** — a book's outline; items are added and edited in a modal, `?item=` previews a generated page (contents, title page, copyright page), and only items of kind `chapter` are numbered and counted. Every event fetches the book again with the caller's scope, and a book the caller may no longer open sends them back to the list.
- **`Web.ChapterLive`** — Leaf autosaves private Markdown via `Drafts.save/5`. Save draft and Review changes require a matching flush. Only explicit confirmation of the reviewed draft creates a revision. Draft writes check the user's current book role and draft version. Viewers see committed text. After each stored draft the page sends Leaf `:mark_saved` with the Markdown it stored (never without `content:`), so text typed during the write still counts as unsaved in the browser. A generated page opened here is sent to its preview on the book page. Leaf keeps `<Figure>` tags (`preserve_tags`) and draws them through `media_url`, which answers only for files in the book's library; the toolbar's Figure button opens the image picker and then a details panel, and the tag is written with Leaf's `:apply_bookmark` on the selection the button reported.
- **`Web.BookForm`** — `viewing_language/0`, `params/3`, `primary_tab?/1`, `merge_contributors/4`.
- **`Web.Activity`** — `log/5`.
- **`Web.WritingAppearance`** — `load/1`, `save/2`, `cast/1`, `to_leaf/1`, `options/1`, `key/0`. The chapter editor's Appearance panel writes through it on every change and hands `to_leaf/1` to Leaf's `appearance` attribute.

**Data model:**

| Table | Schema | Holds |
|---|---|---|
| `phoenix_kit_books` | `Schemas.Book` | Title, `language` (the book's primary language), the title-page, copyright and discovery texts, two years, `contributors` (array of maps), `data` (JSONB: the texts' translations), `settings` (JSONB: translation target codes, `units`), `created_by_uuid`, `trashed_at` |
| `phoenix_kit_books_members` | `Schemas.Member` | `(book_uuid, user_uuid)` unique, `role` in `owner`/`editor`/`viewer` |
| `phoenix_kit_books_chapters` | `Schemas.Chapter` | Title, `kind` (`chapter`, `preface`, `appendix`, `glossary`, `section`; generated: `contents`, `title_page`, `copyright_page`), `include_in_contents` (`nil` = the kind's default), `heading_depth` (contents page only), gallery layout and placements, `position`, `content` (Markdown with block markers), `revision`, `word_count`, `character_count`, `trashed_at` |
| `phoenix_kit_books_formats` | `Schemas.Format` | `book_uuid`, `kind` (`pdf`, `epub`, `web`), `name`, `position`, `settings` (JSONB: the kind's options, lengths in micrometres) |
| `phoenix_kit_books_drafts` | `Schemas.Draft` | V4 private working copies keyed by author and chapter, with UUID, base revision and optimistic version |
| `phoenix_kit_books_chapter_revisions` | `Schemas.ChapterRevision` | `(chapter_uuid, number)` unique, full `content`, `note`, `author_uuid` |

**PubSub topics:** `phoenix_kit_books:book:<uuid>`, carrying `{:books_chapter_saved, %{chapter_uuid, revision, origin}}` and `{:books_book_changed, %{origin}}`. A message never carries text; a subscriber skips its own with `Events.own?/1`. **Settings keys:** `books_enabled` (boolean, written through `Settings.update_boolean_setting_with_module/3`). **User `custom_fields` keys:** `books_writing_appearance` (map of `font`, `size`, `spacing`, `width`; only what the person chose).

**Permissions:** base key `"books"` ("may enter the module"), carried by every tab and enforced by core. Inside the module access is per book: a membership row gives a role, and a book the caller is not a member of answers `:not_found`. Sub-permission `"books.manage"` (`PhoenixKitBooks.manage_permission/0`) overrides membership: `Books.manager?/1` is true for it and for the superadmin key.

## Database & migrations

The module owns its DDL: `PhoenixKitBooks.Migrations` is a versioned coordinator returned from `migration_module/0`, never a new version in core's chain. `mix phoenix_kit.update` generates the host migration that calls it.

- **A released version step is immutable.** A schema change is a new `up_vN`/`down_vN` pair and a bump of `@current_version`, never an edit to an old step.
- **The installed version is a `COMMENT ON TABLE phoenix_kit_books`.** An unstamped install is resolved by inspection; tables in an unknown shape make `up/1` raise rather than stamp them.
- **Prefix safety.** Every `table/2`, `index/3` and `references/2` passes `prefix:`; raw SQL goes through `Helpers.qualify_table/2`.
- **Tables** are prefixed `phoenix_kit_books`, use a UUIDv7 primary key named `uuid` defaulting to core's `uuid_generate_v7()`, and their schemas `use PhoenixKit.SchemaPrefix` — `test/schema_prefix_conformance_test.exs` fails without it.
- **Timestamps are `:utc_datetime_usec`** in both the migration and the schema.
- **`created_by_uuid`, `updated_by_uuid` and `author_uuid` carry no foreign key**, so deleting a user never deletes a book or its history. `members.user_uuid` does, with `ON DELETE CASCADE`.
- **V1** creates books, members, chapters and chapter revisions. **V2** adds `data` to books. **V3** adds the properties: thirteen text columns, two years and `contributors`. **V4** creates the drafts table. **V5** adds `character_count` to chapters and backfills it. **V6** adds `kind`, `include_in_contents` and `heading_depth` to chapters, with a partial unique index (`books_unique_generated_page`) allowing one live generated page of each kind per book.
- **V7** adds the per-item JSONB gallery settings and placements. **V8** creates the formats table, with a partial unique index (`books_one_reflowing_format`) allowing one EPUB and one web edition per book; a format is deleted with its book.
- **`drafts.user_uuid` and `drafts.chapter_uuid` carry foreign keys** with `ON DELETE CASCADE`: a draft is nobody's history. The reference for a larger coordinator is `phoenix_kit_knowledge_base`'s `migrations.ex`.

## Testing

The suite owns its own database, `phoenix_kit_books_test`. Unit tests always run; DB-backed tests carry the `:integration` tag and `test_helper.exs` excludes them when Postgres is unreachable (one classified connection attempt through core's `PhoenixKit.TestSupport.PostgresPreflight`, which prints the reason).

`test_helper.exs` builds the schema with `PhoenixKit.Migration.ensure_current(Repo, log: false)` and then runs this module's own chain through `Test.MigrateBooks` on every boot, starts `PhoenixKit.PubSub.Manager` and `PhoenixKit.ModuleRegistry`, forces core's URL-prefix cache to `"/"` so `Paths.*` produce URLs the test router matches, and starts the test Endpoint only when the DB is available. Support modules in `test/support` are compiled by `elixirc_paths(:test)`; do not `Code.require_file/2` them as well.

`config/test.exs` wires `config :phoenix_kit, repo: PhoenixKitBooks.Test.Repo` and honours `PGUSER`, `PGPASSWORD`, `PGHOST`, `PGDATABASE`, `PGPOOL` and `MIX_TEST_PARTITION`.

| Module | Role |
|---|---|
| `Test.Repo` | Ecto repo for tests |
| `DataCase` | Sandbox setup, auto-tags `:integration` |
| `LiveCase` | `Phoenix.LiveViewTest` with router and endpoint wiring on a shared sandbox; `fake_scope/1`, `put_test_scope/2`, `user_fixture/1` |
| `Test.MigrateBooks` | Runs `PhoenixKitBooks.Migrations` in the test database, as a host's generated migration does |
| `Test.Hooks` | `on_mount :assign_scope` — mirrors the session scope onto the assigns core's admin `live_session` sets |
| `Test.Endpoint` / `Test.Router` / `Test.Layouts` | Minimal Phoenix plumbing; the router mounts the pages under `/admin/books` and `/en/admin/books`. A new page needs a `live` line there |
| `ActivityLogAssertions` | `assert_activity_logged/2`, `refute_activity_logged/2` |

Pure-function tests: `test/phoenix_kit_books/blocks_test.exs`, `blocks_corpus_test.exs`, `diff_test.exs`, `schemas_test.exs`, `errors_test.exs` and `typst/*_test.exs` need no database; the Typst ones run the real typesetter. `books_test.exs` and `chapters_test.exs` are `:integration`; they need real user rows (`LiveCase.user_fixture/1`) because membership references core's users table.

Conformance tests: `test/phoenix_kit_books_test.exs` (behaviour callbacks, tab shape, labels and catalogue, `version/0` against `mix.exs`), `test/core_pin_conformance_test.exs`, `test/schema_prefix_conformance_test.exs`, `test/csp_inline_tags_test.exs`.

A `Scope.can?/2` check only passes in a test with the module registered (`PhoenixKit.ModuleRegistry.register/1`) and enabled (`enable_system/0`). A test that needs an administrator gives the scope the superadmin key instead: `fake_scope(permissions: ["books", "*"])`.

## Feature notes

| Feature | Constraint | Guide |
|---|---|---|
| The `AGENTS.md` skeleton every module follows | Eleven headings in a fixed order, all present; rules and pointers here, feature narrative in `dev_docs/guides/`; no chronology; the Versioning and Pull-requests blocks byte-identical across repos | [`dev_docs/guides/agents-md-skeleton.md`](dev_docs/guides/agents-md-skeleton.md) |

## Versioning & releases

SemVer. The version is single-sourced in `mix.exs` (`@version`); `version/0`
reads it at compile time and the behaviour test asserts against
`Mix.Project.config()[:version]`, so nothing else needs bumping.

Release procedure (the steps the maintainer runs):

1. Bump `@version` in `mix.exs`; add a `CHANGELOG.md` entry headed `## x.y.z - YYYY-MM-DD`.
2. `mix precommit` clean.
3. Commit (`"Bump version to x.y.z"`) and push; verify the push landed.
4. `mix hex.publish`.
5. Tag, matching the form of the newest existing tag (`git tag --sort=-creatordate | head -1` shows it), and push the tag.
6. GitHub release via `gh release create` if the repo does those (`gh release list` shows whether it does).

Tags are immutable pointers: never tag before the commit is pushed and the
publish has succeeded.

## Pull requests & commits

- Commit messages start with an action verb (`Add`, `Update`, `Fix`, `Remove`, `Merge`).
- Version bumps and CHANGELOG entries land with the release commit on upstream, not in feature PRs.
- **Review files** (same rule as `phoenix_kit` core). Where a review goes depends on what was reviewed:

  | What was reviewed | Where the review goes |
  |---|---|
  | One pull request | `dev_docs/pull_requests/{year}/{pr_number}-{slug}/{AGENT}_REVIEW.md` |
  | A release (everything since the last release, before the next) | `dev_docs/release_reviews/{version}/{AGENT}_REVIEW.md` |
  | Anything else (direct commits, a batch of merges, a topic, a week) | `dev_docs/reviews/{YYYY-MM-DD}-{topic}/{AGENT}_REVIEW.md` |

- ⚠️ **`dev_docs/pull_requests/` holds pull requests only.** Every folder in it starts with a real PR number. A review of anything that is not one PR goes to `release_reviews/` or `reviews/`. A review of several PRs at once writes one file per PR there and its summary in `reviews/`.
- **Only `pull_requests/` has a `{year}/` level.** `release_reviews/` is by version (`1.2.0`, no `v`), `reviews/` by the day of the review and a topic (`2026-11-05-direct-commits`).
- **A release review is filed under the version it is for**, not under a date. The folder is made when the first review is written, and is used by every agent reviewing that release.
- **Each agent writes its own file** (`CLAUDE_REVIEW.md`, `CODEX_REVIEW.md`, `GEMINI_REVIEW.md`, …) and never edits another agent's. A second review of the same thing by the same agent is a new section in its own file, or a file with the date in its name (`CODEX_REVIEW_2026-11-21.md`). `FOLLOW_UP.md` beside the reviews records how each finding was resolved.
- **A review is written to its file, not only said in the chat.** A review that fixed things names the commits.
- **Severities:** `BUG - CRITICAL/HIGH/MEDIUM`, `IMPROVEMENT - HIGH/MEDIUM`, `NITPICK`.

## TODOs

- **Answer the open questions left in the design document** (the first book type, the web reading edition) before the code each one touches.
- **Finish the figure block** in the order `dev_docs/2026-12-03-figures.md` gives: galleries as figure blocks, the removal guard over chapter text, a readable diff for figures.
- **Watch a browser add and edit a figure.** The tests cover what the page sends Leaf; nobody has yet seen the bookmark land the tag at the caret or replace a selected figure.
- **Repeat the browser checks on Leaf 0.15.** Its changelog says the saved-text acknowledgment (leaf#10), reference-style links (leaf#16) and footnotes (leaf#13) are done, and the tests here cover what the page sends; nobody has yet watched a browser do it. Type, wait for the autosave, reload: no leave-page warning. Open a chapter with `[text][ref]` links and a footnote, change one word elsewhere, review: one edited block.
- **Build the rest of the visual editor on the Pages tab**, in this order: a front-matter template with its own numbering, and a template per format; then per-block, per-format layout settings keyed by block ID. Also: cache a typeset book outside the page's process; generate in a background job once a book takes long enough that the member should not have to keep the page open; EPUB and the web edition as further generators in `Editions`.
- **Ask the `typst` package for a query function.** Marks are read out of the SVG because the package cannot answer where a label landed; a query would replace the link wrapper and the SVG walk in `Pages`.
- **Check tab priority 660 against the installed module set** before the first release; a collision only reorders the sidebar.
