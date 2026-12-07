# Weekly review, 2026-12-05

Review of the changes from 2026-11-30 through 2026-12-04 (`c54268c`..`1f8e76d` — outline item types, translation language settings, Leaf saved-text acknowledgment, per-writer appearance, private book galleries and drag-and-drop outline, Media tab and shared book header, gallery removal guard, `<Figure>` blocks, and Formats/Units) together with the uncommitted working-tree changes present at review start.

All findings below were fixed in the working tree and verified against the test suite and `mix precommit`.

---

## 1. BUG - HIGH — `Formats.update/4` erased `format.name` whenever `"name"` was omitted

`Formats.cast/4` defaulted a missing `"name"` key (`nil`) to `""`, contradicting the module's documented contract that omitted fields keep the format's stored value. Calling `Formats.update(scope, book, uuid, %{"size" => "letter"})` silently wiped the format's name.

- **Fix:** Passed the current name into `Formats.cast/5` (`""` on create, `format.name` on update) so `nil` preserves the existing name while an explicit `"name" => ""` clears it.
- **Verification:** Extended [formats_test.exs](../test/phoenix_kit_books/formats_test.exs) to verify preservation on partial update and clearing on `""`.
- **Source:** [Formats](../lib/phoenix_kit_books/formats.ex)

## 2. BUG - HIGH — `Galleries.RemovalGuard` crashed on non-UUID `books-*` system libraries and ran N+1 book queries

`files_by_book/1` stripped the `"books-"` prefix from any system library slug and passed the result straight into an `Ecto.UUID` query (`c.book_uuid in ^book_uuids`). Any unrelated system library whose slug started with `"books-"` (e.g. `books-custom`) raised `Ecto.Query.CastError`, as did malformed `file_uuids`. In addition, `places/2` called `Books.fetch_book/2` inside the comprehension for every `{gallery, file_uuid}` match.

- **Fix:** Validated both `file_uuids` and extracted book UUIDs with `Books.cast_uuid/1`, matched live private system libraries (`visibility == "private"`, `is_nil(trashed_at)`), short-circuited empty lists, and loaded each distinct book once per call.
- **Verification:** Added regression test with `[]`, malformed file UUIDs, and a `books-custom` system library in [book_media_live_test.exs](../test/phoenix_kit_books/web/book_media_live_test.exs).
- **Source:** [RemovalGuard](../lib/phoenix_kit_books/galleries/removal_guard.ex)

## 3. BUG - HIGH — `ChapterLive` trusted cached `book.role` on figure save/pick and could carry signed image URLs across books

- `handle_event("figure_save", ...)` checked cached `can_write?(socket)` instead of re-checking write authorization in Postgres (and `picked/2` did not re-check write authorization). A writer downgraded to viewer while the figure dialog was open could still insert a figure into the editor buffer.
- `put_book/2` did not clear `figure_urls`, `media_url`, or `library` when switching to a different `book.uuid`, so signed URLs from a previously visited book stayed in socket state.
- Opening a figure dialog while another figure dialog/picker was open did not call `close_figure/1`, risking a leaked Leaf bookmark or unregistered `MediaBrowser` picker.
- Pasting or typing a `<Figure file="..."/>` from the book's library did not resolve its URL until a full reload because `persist/2` did not call `put_figure_urls/2`.

- **Fix:** Re-checked `Books.fetch_book/2` + `Books.authorize/3` in `figure_save` and `picked`; reset `figure_urls`, `media_url`, and `library` when `book.uuid` changes; closed any prior figure dialog in `open_figure/2`; refreshed `figure_urls` on `persist/2` (caching misses as `nil` to avoid repeated queries, while `picked` and `open_figure` refresh on demand); guarded `can_write?/1` against `book: nil`.
- **Verification:** Added tests for mid-dialog viewer downgrade and pasted figure URL resolution in [chapter_live_test.exs](../test/phoenix_kit_books/web/chapter_live_test.exs).
- **Source:** [ChapterLive](../lib/phoenix_kit_books/web/chapter_live.ex)

## 4. BUG - HIGH — `Figures` code masking missed double-backtick spans and CRLF fences; unclosed tags swallowed later figures

- `@inline_code ~r/`[^`\n]*`/` matched the opening `` `` `` of a double-backtick inline code span (`` `` <Figure file="..."/> `` ``) as an empty span, leaving the sample tag unmasked for `Figures.files/1` and `split_top_level/1`.
- `fence_close?/2` matched `[ \t]*\z` without `\r?`, so a fenced code block in CRLF (`\r\n`) Markdown never closed and masked the rest of the chapter.
- `code_ranges/1` combined descending fence ranges with ascending inline ranges that could overlap inside fences.
- `@figure` used `(.*?)` across lines, allowing an unclosed `<Figure file="a">...` to swallow everything through a later `</Figure>`.
- `split_top_level/1` checked only `line_start?`, splitting `<Figure .../> beside text` mid-line into two blocks.
- `Figures.prose/1` stripped tags without unescaping caption entities (`&lt;`, `&amp;`), causing `1 &lt; 2 &amp; 3` to count `&lt;` and `&amp;` as words.

- **Fix:** Replaced fence + inline scanning with a single-pass, disjoint, descending `code_ranges/1` scanner supporting multi-backtick CommonMark inline spans and CRLF fences; tightened `@figure`'s body to reject nested `<Figure`/`</Figure` tags; required `line_end?/2` in `split_top_level/1`; decoded caption entities in `prose/1`.
- **Verification:** Added unit tests for double-backtick spans, CRLF fences, unclosed tags, inline trailing text, and caption entity word counting in [figures_test.exs](../test/phoenix_kit_books/figures_test.exs).
- **Source:** [Figures](../lib/phoenix_kit_books/figures.ex)

## 5. BUG - HIGH — NUL bytes (`<<0>>`) accepted in text/JSONB inputs could crash Postgres or block draft saves

`String.valid?/1` in Elixir accepts `<<0>>`, which PostgreSQL rejects in `text` and `jsonb` columns with `Postgrex.Error`:

- `Figures.cast/2` allowed `<<0>>` in caption/alt/credit, allowing insertion into Leaf before every subsequent autosave failed with `:not_text`.
- `Formats.cast/5` allowed `<<0>>` in `format.name`.
- `Galleries.update/4` (`{:details, ...}`) allowed `<<0>>` in image caption/credit/alt.
- `Schemas.Book.text?/2` allowed invalid UTF-8 and `<<0>>` in `data` and `contributors` JSONB maps.
- `Drafts.commit/6` rejected `<<0>>` in revision notes but did not check `String.valid?/1`.

- **Fix:** Rejected `<<0>>` (and invalid UTF-8 where missing) at validation time across all five boundaries.
- **Verification:** Added NUL-byte rejection tests in [figures_test.exs](../test/phoenix_kit_books/figures_test.exs), [formats_test.exs](../test/phoenix_kit_books/formats_test.exs), and [gallery_test.exs](../test/phoenix_kit_books/web/gallery_test.exs).
- **Sources:** [Figures](../lib/phoenix_kit_books/figures.ex), [Formats](../lib/phoenix_kit_books/formats.ex), [Galleries](../lib/phoenix_kit_books/galleries.ex), [Book schema](../lib/phoenix_kit_books/schemas/book.ex), [Drafts](../lib/phoenix_kit_books/drafts.ex)

## 6. BUG - MEDIUM — Custom PDF summary mislabelled orientation; concurrent format creates could race

- `BookFormatsLive.summary/2` displayed `settings["orientation"]` verbatim for custom pages. Typing `200 × 130 mm` with the default `"portrait"` dropdown rendered `200 × 130 mm · Portrait`; a `200 × 200 mm` square page also rendered `Portrait`.
- `Formats.create/4` computed `position` and checked `@max_formats` outside any lock or transaction, allowing concurrent creates to assign duplicate positions or bypass the 30-format limit.
- `Formats.create/4`, `update/4`, and `delete/3` did not advance `book.updated_at` (unlike `set_units/3`, chapters, and galleries). `Formats.write_units/2` updated `updated_at` in SQL without updating the returned struct and did not filter `is_nil(b.trashed_at)`.

- **Fix:** Derived the PDF summary orientation from `Formats.page_size/1` (`width > height` → Landscape, `width < height` → Portrait, `width == height` → omitted); wrapped `Formats.create/4` in a transaction with a per-book advisory lock (`phoenix_kit_books:formats:<uuid>`); touched `book.updated_at` on create/update/delete; filtered `is_nil(b.trashed_at)` and returned the fresh `updated_at` in `write_units/2`.
- **Verification:** Added custom summary, `updated_at`, and trashed-book tests in [book_formats_live_test.exs](../test/phoenix_kit_books/web/book_formats_live_test.exs) and [formats_test.exs](../test/phoenix_kit_books/formats_test.exs).
- **Sources:** [Formats](../lib/phoenix_kit_books/formats.ex), [BookFormatsLive](../lib/phoenix_kit_books/web/book_formats_live.ex)

## 7. BUG - MEDIUM — LiveView navigation, PubSub subscriptions, and stale-record edge cases

- **Cross-book navigation on Media tab:** `BookMediaLive.handle_params/3` skipped `load/2` whenever `socket.assigns.book` was truthy instead of checking `book.uuid == uuid`, so navigating to another book's media kept showing the previous book.
- **Duplicate/stale PubSub subscriptions & double reloads:** `GalleryLive` subscribed on every `handle_params/3` without tracking `subscribed`; `BookMediaLive` and `BookFormatsLive` tracked `subscribed` as a boolean instead of `book.uuid` and did not skip `Events.own?/1` or guard `book: nil` in `handle_info/2`. `BookFormatsLive` also left the edit modal open if the format being edited was deleted.
- **Trashed-book & trashed-chapter updates:** `Books.update_book/3` (`write_book/2`) locked the book row without `is_nil(b.trashed_at)` and dropped the virtual `role` field on the returned struct. `Chapters.rename_chapter/4` updated the caller's struct without re-fetching the live chapter, allowing updates on a concurrently trashed chapter.
- **`Galleries` edge cases:** `Galleries.settings/1` crashed if `chapter.gallery` was `nil`; `library_images/3` ran a query for `[]` and could raise `CastError` on malformed IDs; `{:add, ids}` failed to match uppercase UUIDs against lowercased Postgres UUIDs.
- **`Chapters` edge cases:** `contents_headings/3` queried the DB when `entries == []` and passed `nil` content to `MDEx.parse_document/1`; `move_chapter/4` had no fallback clause for invalid directions.
- **Book outline & books list polish:** `BookLive` did not re-check write role on `rename_chapter`, left the rename modal open if the renamed chapter was trashed, and did not guard `is_map(params)` on chapter form events; `BooksLive` used bare `book.title` instead of `Book.title_in/2` in trash/restore flash messages; `BookPropertiesLive` lacked `is_binary/1` / `%Ecto.Changeset{}` guards on language picker events.

- **Fix:** Fixed all of the above across the affected contexts and LiveViews.
- **Verification:** Added tests in [chapters_test.exs](../test/phoenix_kit_books/chapters_test.exs), [formats_test.exs](../test/phoenix_kit_books/formats_test.exs), [book_formats_live_test.exs](../test/phoenix_kit_books/web/book_formats_live_test.exs), and [gallery_test.exs](../test/phoenix_kit_books/web/gallery_test.exs).
- **Sources:** [Books](../lib/phoenix_kit_books/books.ex), [Chapters](../lib/phoenix_kit_books/chapters.ex), [Galleries](../lib/phoenix_kit_books/galleries.ex), [BookMediaLive](../lib/phoenix_kit_books/web/book_media_live.ex), [BookFormatsLive](../lib/phoenix_kit_books/web/book_formats_live.ex), [GalleryLive](../lib/phoenix_kit_books/web/gallery_live.ex), [BookLive](../lib/phoenix_kit_books/web/book_live.ex), [BooksLive](../lib/phoenix_kit_books/web/books_live.ex), [BookPropertiesLive](../lib/phoenix_kit_books/web/book_properties_live.ex)

---

## Working-tree fixes reviewed and kept

These fixes were already present as unstaged edits before this review and were audited alongside this week's commits:

- Carving top-level `<Figure>` blocks out before MDEx parsing in [Blocks](../lib/phoenix_kit_books/blocks.ex) and separating them before heading extraction in [Chapters](../lib/phoenix_kit_books/chapters.ex) so a figure never swallows a following block or heading.
- Locking `phoenix_kit_books` rows (`FOR UPDATE`) in [Books.update_book/3](../lib/phoenix_kit_books/books.ex) and atomic `jsonb_set` in [Formats.set_units/3](../lib/phoenix_kit_books/formats.ex) so concurrent property and unit edits do not overwrite each other's `settings` keys (extended above with `is_nil(trashed_at)` and preserved `role`/`updated_at`).
- Keeping custom PDF sides as typed in [Formats.page_size/1](../lib/phoenix_kit_books/formats.ex), resetting width/height when switching back to a named size, pre-populating Custom from the turned page and swapping sides on orientation change in [BookFormatsLive](../lib/phoenix_kit_books/web/book_formats_live.ex), and closing an open format form if another session changes the book's unit system.
- Normalizing comma decimal separators in [Units.parse/3](../lib/phoenix_kit_books/units.ex) before comparing against `show/2`.
- Validating selected figure file UUIDs against the book's library in [ChapterLive](../lib/phoenix_kit_books/web/chapter_live.ex) on save.
- Hiding `include_in_contents` with a CSS class instead of `:if` in [BookLive](../lib/phoenix_kit_books/web/book_live.ex) so toggling through `contents` preserves an explicit choice.
- Advancing `book.updated_at` on [Galleries.update/4](../lib/phoenix_kit_books/galleries.ex), and aligning doc/spec notes in [Chapters](../lib/phoenix_kit_books/chapters.ex), [BookHeader](../lib/phoenix_kit_books/web/book_header.ex), and [mix.exs](../mix.exs).

---

## Verification

- `MIX_ENV=test mix test` — **291 tests, 0 failures** (up from 280; includes all DB-backed `:integration` tests and Gettext completeness checks for `et` and `ru`).
- `mix precommit` — **passed cleanly** (`compile --force --warnings-as-errors`, `deps.unlock --check-unused`, `mix hex.audit`, `format --check-formatted`, `credo --strict` across 69 files / 881 mods & funs, and `dialyzer`).

## Open follow-ups

- **Browser verification on Leaf 0.13.9:** Still pending from the module's TODOs — test adding/editing a `<Figure>` via bookmark in a real browser, saved-text acknowledgment on reload, and reference links/footnotes round-trips.
- **Figure follow-ups (`dev_docs/2026-12-03-figures.md`):** Galleries as figure blocks, extending `RemovalGuard` to inspect chapter text for `<Figure>` references, and readable figure diffs in revision review.
- **CI for Postgres-backed tests:** Ensure automated runs execute `MIX_ENV=test mix test` with Postgres available so `:integration` tests are not silently skipped.
