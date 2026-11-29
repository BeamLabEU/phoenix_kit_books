# Progress report and handoff, 2026-11-29

**Repository:** `BeamLabEU/phoenix_kit_books`, branch `main`, at commit `7a823d9`.
**Read first:** [`AGENTS.md`](../AGENTS.md) for the rules and the architecture, and [`2026-11-28-design.md`](2026-11-28-design.md) for the plan and every product decision. This document says where the work stands and what to do next; it does not repeat those two.

## Where things stand

A person can create a private book, fill in its title-page, copyright and catalogue data in every language of the site, manage its chapters, and write each chapter in the Leaf editor. Every save is a revision. Nothing is typeset or published yet, and the history and diff pages are not built.

The module runs in the host app (`/www/app`) on the dev site, where Books is enabled and its tables are at version 3. The pages were checked there by hand by Dmitri: creating a book, the properties page, and returning from it after Save.

| Check | Result |
| --- | --- |
| `MIX_ENV=test mix test` | 189 tests, 0 failures |
| `mix precommit` | Clean |
| Working tree | Clean, pushed |

## What was done today

1. **Database tests ran for the first time.** A Postgres test server became available. Two failures surfaced and were fixed: the word count counted a standalone Markdown mark (the `#` of a heading) as a word, and list queries returned an empty string instead of `nil` for text they had not loaded.
2. **Books list** (`/admin/books`): the caller's books, every book for a holder of `books.manage`, trash and restore, a Properties button per row.
3. **Book page** (`/admin/books/:uuid`): chapters in order with add, rename, move up and down, trash and restore; the subtitle and authors under the title.
4. **Chapter editor** (`/admin/books/:uuid/chapters/:chapter`): Leaf in visual mode, Save with an optional note. A save from an outdated revision is refused, and a save by someone else is announced on the open page.
5. **Language tabs.** Book forms use core's `MultilangForm`, as other PhoenixKit modules do.
6. **Book properties** (`/admin/books/:uuid/properties`, and `/admin/books/new/properties` for a new book): three tabs, Title page, Copyright page and Discovery, under the language tabs. Contributors are typed names with a role, written per language.
7. **Dependencies.** Core went from 3.9.0 to 3.10.0 and `leaf` is now a direct dependency. The host app's packages were updated and its dev database migrated.

## Decisions made today

All of these are recorded in the design document.

| Topic | Decision |
| --- | --- |
| Language field | Kept and renamed **Primary language**: the language the book is written in and translations are made from. It need not be the site's main language |
| Language tabs | Every text in the properties is translatable; a language without its own text shows the main one |
| Authors | Typed names with a role, not user accounts; each name can be written per language |
| Edition | Optional. A first edition leaves it empty and nothing is printed |
| ISBN | Not in the properties; entered with the formats, which are not built |
| Cover images | Not in the properties; where they go is open (see below) |
| Properties form | One page for creating and editing; Save and Cancel return to the page the person came from |
| Two people in one chapter | No editing lock. The first save wins; the other editor is warned and can load the newer version, losing unsaved text. This replaces the planned read-only mode, which needed a dependency on the publishing module |
| Production | No deploy yet; work continues on dev |

## Not verified

- **Leaf's Markdown round trip.** The tests stand in for Leaf's browser half. Nobody has yet checked what Leaf's visual mode does to Markdown it did not edit. The check: paste a long chapter, save, change one word, save again, and confirm nothing else changed. There is no diff page yet to show this.
- **The language tabs in a browser** with a second language were built against tests; Dmitri confirmed the properties page works, but the per-language contributor names were not specifically reported as checked.
- **Estonian and Russian translations** of about 110 interface strings were written by the agent and not reviewed by a native speaker.

## Open questions for Dmitri

1. **How does an author reach a translation of the book?** Through the same language tabs (one book, a tab per language on the book page and in the chapter editor), or as a separate variant of the book, as the design currently plans. This decides how chapter titles and chapter text get their languages.
2. **Where do cover images live:** with each format, in the layout view, or both? The recommendation on record is a cover per format, designed in the layout view, with the front image reused for discovery.
3. **What comes next from the book's structure:** chapter kinds and parts (front matter, body, back matter), or editions?
4. Still open from earlier: the first book type (text-heavy or illustrated), the media placeholder (with Alex), and what the web reading edition consists of.

One inconsistency to keep in mind for question 1: core's language tabs treat the site's main language as the main one for every record. For an Estonian book on an English-first site, the "main" title is the English tab's. That is harmless for titles and wrong for chapter text, where the book's primary language must be the original.

## Suggested next steps

In this order unless the answers above change it:

1. **History and diff pages.** The storage and the diff function exist and are tested; only the pages are missing. They also give the tool for checking Leaf's round trip.
2. **Chapter kinds and parts**, so a book has front matter, body and back matter, and numbering follows.
3. **Formats and sizes** in the properties, which is where ISBNs and covers attach.
4. **PDF preview** through Typst, which is the first thing that uses the title-page and copyright data.

For Alex and Leaf, the list so far: a denser editor layout, toolbar items for book publishing, AI features in the editor later, and the media placeholder. Leaf 0.13 already has preserved custom tags with picture previews and host-defined toolbar buttons, which may be enough for a first media placeholder.

## Working in this environment

- **Tests:** `MIX_ENV=test mix test`. The shell exports `MIX_ENV=dev`, so the override is required. The `PG*` variables point at the throwaway server `postgres-test`; do not override them and never point tests at the `postgres` or `pgbouncer` hosts.
- **Before a commit:** `mix precommit`. Commits go straight to `main`.
- **Host app:** `/www/app` uses this checkout as a path dependency in dev. After a change here, restart it with `supervisorctl restart elixir`; logs are in `/var/log/elixir.log`.
- **After a new migration version here:** in `/www/app`, run `PORT=4099 mix phoenix_kit.update -y`. The spare port is needed because the dev server holds port 4000. Then restart.

## State of the host app

`/www/app` has uncommitted changes, left that way on purpose:

- `mix.exs` and `mix.lock`: the dependency updates and the dev-only path dependency on this module.
- Eight generated migrations in `priv/repo/migrations`, dated 2026-11-29, three of them for Books (V1, V2, V3), plus `.phoenix_kit.exs` and one cron line in `config/config.exs`.
- Two changes that predate this work: `assets/css/_phoenix_kit_sources.css` and `lib/dmitri_don_web/endpoint.ex`.

**The three Books migrations must not reach production as they are.** They call `PhoenixKitBooks`, which the host has only in dev because the module is not on Hex. Publish the module, or give the host a Hex or git requirement for it, before those files are committed and deployed.
