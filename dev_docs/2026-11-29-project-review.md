# Project review, 2026-11-29

The review covered the current Books implementation, its tests, and the handoff. Items are listed in the order to address them.

## 1. BUG - HIGH — Save can clear the dirty state for unwritten edits

Books waits for a Leaf flush, then commits the returned Markdown. If the flush times out, Books commits the last text Leaf reported. Both paths send `mark_saved`. In Leaf 0.13.5 that command takes the browser's current Markdown as its saved baseline. If the author types after the flush snapshot, or the timeout buffer was already behind, the browser can treat unwritten text as saved and skip the navigation warning.

- Books now reports the timeout and leaves the draft and note in place for a retry. A late response to the timed-out request is ignored.
- Leaf owns the browser's saved baseline. Extend `mark_saved` to accept the acknowledged Markdown or a reference to the matching flush snapshot. Books should send that acknowledgment after the database write succeeds. Leaf should compare the current buffer to the acknowledged snapshot, so edits typed during Save stay dirty. [Leaf issue #10](https://github.com/alexdont/leaf/issues/10)
- Resolved on 2026-12-01. Leaf 0.13.6 added `mark_saved` with `content:` (released to Hex as 0.13.7). Books now requires Leaf 0.13.7 and sends the stored Markdown after every draft write. The browser checks below have not been repeated on 0.13.7.
- Cover a delayed flush and typing between flush and acknowledgment. Check the persisted revision and the browser's navigation warning.

Sources: [Books save flow](../lib/phoenix_kit_books/web/chapter_live.ex#L121), [Leaf command handling in this checkout](../deps/leaf/priv/static/assets/leaf.js#L19085).

## 2. BUG - HIGH — Link reference definitions can break the Markdown round trip

A chapter containing only `[source]: https://example.com` becomes empty. Starting with that definition, followed by a blank line and `[source]`, can expose an internal block marker in the editor. Saving the resulting text unchanged adds another marker. Both cases were reproduced directly with `Blocks`. Fixed in Books. A regression test checks that both inputs retain their definitions, block IDs, and stored Markdown across save, reload, and resave. [Block segmentation](../lib/phoenix_kit_books/blocks.ex#L171)

## 3. BUG - MEDIUM — A note on an unchanged draft can disappear

The context skips a revision when the prose is unchanged, and the LiveView clears the note on success. Decide whether a note should name the existing revision or create a new checkpoint with the same text. [Context](../lib/phoenix_kit_books/chapters.ex#L191) · [Save acknowledgment](../lib/phoenix_kit_books/web/chapter_live.ex#L167)

Resolved through the private draft workflow. The editable summary now belongs to revision review. An unchanged comparison offers no revision form.

## 4. BUG - MEDIUM — Concurrent chapter moves can race

Reordering validates the live chapter list before opening the transaction and updates rows in the requested order. Two moves can acquire row locks in opposite orders. Create, trash, and restore can also change the chapter set between validation and the write. Serialize order changes per book and validate inside the transaction. [Reorder entry point](../lib/phoenix_kit_books/chapters.ex#L144) · [Row updates](../lib/phoenix_kit_books/chapters.ex#L385)

Resolved. Chapter creation, trash, restore and reorder now acquire the same transaction-scoped PostgreSQL advisory lock for a book. The move buttons apply their direction to the order read under that lock. A full replacement order validates the live chapter set after acquiring the lock. Two-connection integration tests exercise overlapping moves and insertion during a reorder.

## Release checks

- Browser check performed with Chromium, Leaf 0.13.5, the Books test endpoint and disposable Postgres data. In a 16-block chapter containing a heading, prose, a list and a quotation, **Review changes** on untouched text found no changes. Replacing one adjective in visual mode and committing produced exactly one edited block and 15 unchanged blocks. The stored Markdown matched the expected text.
- A second fixture added a reference link, emphasis, a table and a fenced code block. Reviewing the untouched chapter in visual mode rewrote `[source][press]` and its separate `[press]: https://example.com/press` definition as `[source](https://example.com/press)`. With the same one-word edit elsewhere, the committed diff contained two edited blocks and 17 unchanged blocks. This reproduces a browser conversion issue in addition to the storage parser bug fixed in item 2.
- Chromium's unload handler canceled navigation immediately after typing. After **Save draft** completed, a real reload still triggered the unsaved-changes dialog. Repeat the untouched review, one-word edit and reload checks after integrating the snapshot acknowledgment in Leaf issue #10.
- Add CI for the Postgres-backed suite. The PhoenixKit floor was since raised to 3.10.0, the version the suite runs against, so the 3.5.0 floor no longer needs verifying. The review ran `MIX_ENV=test mix test` against PhoenixKit 3.10.0 with 189 tests and zero failures. This shell exports `MIX_ENV=dev`, so the explicit test environment is required here.
- Ensure the production host can resolve Books before deploying its generated Books migrations. [Host state at handoff](2026-11-29-progress-and-handoff.md#state-of-the-host-app)

The initial release scope also needs a decision. If the first author needs PDF output, establish whether the first book is mostly prose or illustrated before choosing the default template.
