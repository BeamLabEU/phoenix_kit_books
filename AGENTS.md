# AGENTS.md

Guidance for AI agents working on `phoenix_kit_books`.

## Overview

A PhoenixKit plugin module for writing books: each book is a git repository of Markdown chapters, edited in the admin and typeset to PDF. Today it is the scaffold — the `PhoenixKit.Module` implementation, one admin tab and an empty landing page — plus the pure block-ID and prose-diff code that storage will be built on. The design it grows into is `dev_docs/2026-11-28-design.md`; read it before adding a feature, and treat it as a plan, not as a description of the code.

- **Depends on:** `phoenix_kit` `>= 3.5.0 and < 4.0.0` (Hex), `phoenix_live_view` `~> 1.1` and `gettext` `~> 1.0` (the module's own backend). No sibling `phoenix_kit_*` deps. `rustler` is an optional dep so MDEx's Rust NIF can build from source where no precompiled NIF fits (the same escape hatch core carries).
- **Consumed by:** nothing.
- **Admin surface:** one tab, `/admin/books`, in the `:admin_modules` sidebar group at priority 660.
- **Module key** `"books"`; settings prefix `books_` (one key today: `books_enabled`).

## What this module does NOT do

- **No books yet.** No context module, no schemas, no migrations, no git storage, no editor, no PDF. `Blocks` and `Diff` are pure functions over Markdown strings that nothing calls yet. `BooksLive` renders an empty state from a hardcoded empty list. The design document lists what is planned and in which order.
- **No `Errors` dispatcher**, because nothing returns `{:error, atom}` yet. Add one with the context module; `phoenix_kit_locations`' `errors.ex` is the reference.
- **No route module, no supervised processes, no Oban queue, no JS bundle.** `route_module/0`, `children/0`, `oban_queues/0` and `js_sources/0` stay at their defaults until a feature needs them.
- **The `books.manage` sub-permission is declared but checked nowhere**, because there is nothing to manage yet. The first mutating action checks it with `Scope.can?/2`.

Extending the scaffold follows `phoenix_kit_hello_world`'s order: context module → schemas with the migration coordinator that creates their tables → `Errors` dispatcher.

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

- `mix quality` — `format` + `credo --strict` + `dialyzer` (applies formatting).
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
- **Activity logging**, once there is something to log: `PhoenixKit.Activity.log("books", "resource.verb", PhoenixKitWeb.Actor.opts(socket) ++ [...])`. It never raises; branch on its result. No PII in `metadata`.
- **Keep the core pin in the compound form** (`>= 3.5.0 and < 4.0.0`). A three-segment `~> 3.5.0` locks out every later core minor for hosts. `test/core_pin_conformance_test.exs` fails the build on a narrowed pin and on a committed `path:` dep.
- **Dev documents** live in `dev_docs/`, dated `YYYY-MM-DD-<name>.md`; undated guides in `dev_docs/guides/`. `docs/` belongs to the doc generation workflow — write nothing there by hand.
- **Block matching is tuned against a corpus.** `test/phoenix_kit_books/blocks_corpus_test.exs` holds realistic edits with the IDs each must keep. A change to `Blocks.attach/3`, `similarity/2` or the threshold adds its case there first; a test fails when the default threshold leaves the range the corpus accepts.
- **No soft-delete sentinel** — the module owns no records yet.

### Landmines

- **A plugin route hand-written in the host router** loses the admin layout and crashes navigation with "navigate event failed because you are redirecting across live_sessions". Fix: `live_view:` on a tab, or a route module.
- **Flash assertions after a click event return nothing** unless the test layout renders flashes. `PhoenixKitBooks.Test.Layouts.app/1` renders them deliberately — do not simplify it away.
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
├── gettext.ex                        # The module's own Gettext backend
├── paths.ex                          # Path helpers over PhoenixKit.Utils.Routes.path/1
└── web/
    ├── books_live.ex                 # Landing page: the books list (empty state only)
    └── csp.ex                        # Feature-detecting door to core's CSP nonces
priv/gettext/                         # default.pot + en, et, ru catalogues
dev_docs/                             # Design document and guides
```

- **`PhoenixKitBooks`** — required callbacks plus `version/0`, `permission_metadata/0`, `admin_tabs/0`, `css_sources/0`; `translatable_labels/0` and `manage_permission/0` are its own helpers.
- **`PhoenixKitBooks.Blocks`** — `parse/1` (stored Markdown → blocks, IDs read from `<!--b:uuid-->` marker lines), `to_markdown/1` (what the editor gets), `attach/3` (edited Markdown → blocks carrying the old IDs), `dump/1` (blocks → stored Markdown), `similarity/2`. Block text is sliced from the source by line, never re-rendered.
- **`PhoenixKitBooks.Diff`** — `chapters/2` (two Markdown strings → `[%Change{}]`), `words/2`, `changed?/1`.
- **`PhoenixKitBooks.Paths`** — `index/0`.
- **`Web.BooksLive`** — sets `page_title`, renders `<.empty_state>`.

**Data model:** none. **PubSub topics:** none. **Settings keys:** `books_enabled` (boolean, written through `Settings.update_boolean_setting_with_module/3`).

**Permissions:** base key `"books"` ("may enter the module"), carried by every tab and enforced by core. Sub-permission `"books.manage"` (`PhoenixKitBooks.manage_permission/0`), an additive grant the module checks itself with `Scope.can?/2`.

## Database & migrations

**None yet.** `migration_module/0` stays at its `nil` default. When the first table lands, the module owns its DDL: a versioned coordinator in this repo, returned from `migration_module/0`, never a new version in core's chain. `phoenix_kit_hello_world`'s `lib/phoenix_kit_hello_world/migrations.ex` is the commented template and its AGENTS.md "Database & migrations" section holds the rules (immutable version steps, version in a `COMMENT ON TABLE`, prefix safety). Tables are prefixed `phoenix_kit_books`, use a UUIDv7 primary key named `uuid`, and their schemas `use PhoenixKit.SchemaPrefix` — `test/schema_prefix_conformance_test.exs` fails without it.

## Testing

The suite owns its own database, `phoenix_kit_books_test`. Unit tests always run; DB-backed tests carry the `:integration` tag and `test_helper.exs` excludes them when Postgres is unreachable (one classified connection attempt through core's `PhoenixKit.TestSupport.PostgresPreflight`, which prints the reason).

`test_helper.exs` builds the schema with `PhoenixKit.Migration.ensure_current(Repo, log: false)` on every boot, starts `PhoenixKit.PubSub.Manager` and `PhoenixKit.ModuleRegistry`, forces core's URL-prefix cache to `"/"` so `Paths.*` produce URLs the test router matches, and starts the test Endpoint only when the DB is available. Support modules in `test/support` are compiled by `elixirc_paths(:test)`; do not `Code.require_file/2` them as well.

`config/test.exs` wires `config :phoenix_kit, repo: PhoenixKitBooks.Test.Repo` and honours `PGUSER`, `PGPASSWORD`, `PGHOST`, `PGDATABASE`, `PGPOOL` and `MIX_TEST_PARTITION`.

| Module | Role |
|---|---|
| `Test.Repo` | Ecto repo for tests |
| `DataCase` | Sandbox setup, auto-tags `:integration` |
| `LiveCase` | `Phoenix.LiveViewTest` with router and endpoint wiring on a shared sandbox; `fake_scope/1`, `put_test_scope/2`, `user_fixture/1` |
| `Test.Hooks` | `on_mount :assign_scope` — mirrors the session scope onto the assigns core's admin `live_session` sets |
| `Test.Endpoint` / `Test.Router` / `Test.Layouts` | Minimal Phoenix plumbing; the router mounts the pages at `/admin/books` and `/en/admin/books`. A new page needs a `live` line there |
| `ActivityLogAssertions` | `assert_activity_logged/2`, `refute_activity_logged/2` |

Pure-function tests: `test/phoenix_kit_books/blocks_test.exs`, `blocks_corpus_test.exs` and `diff_test.exs` need no database.

Conformance tests: `test/phoenix_kit_books_test.exs` (behaviour callbacks, tab shape, labels and catalogue, `version/0` against `mix.exs`), `test/core_pin_conformance_test.exs`, `test/schema_prefix_conformance_test.exs`, `test/csp_inline_tags_test.exs`.

A `Scope.can?/2` check only passes in a test with the module registered (`PhoenixKit.ModuleRegistry.register/1`) and enabled (`enable_system/0`).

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
- Review files live in `dev_docs/pull_requests/{year}/{pr_number}-{slug}/{AGENT}_REVIEW.md`, one file per reviewing agent, never edited by another agent; `FOLLOW_UP.md` records how each finding was resolved. Severities: `BUG - CRITICAL/HIGH/MEDIUM`, `IMPROVEMENT - HIGH/MEDIUM`, `NITPICK`.

## TODOs

- **Answer the open questions left in the design document** (images in the repository or by reference, what `books.manage` grants over private books, image placeholders and Leaf markers, page sizes) before the code each one touches.
- **Verify Leaf's Markdown round trip** when the chapter editor is built: loading and saving an untouched chapter must produce no commit.
- **Check tab priority 660 against the installed module set** before the first release; a collision only reorders the sidebar.
