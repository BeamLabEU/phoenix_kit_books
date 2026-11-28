# phoenix_kit_books

Book-writing module for [PhoenixKit](https://github.com/BeamLabEU/phoenix_kit).
Each book is a git repository of Markdown chapters, edited in the admin and
typeset to PDF with Typst.

**Status: scaffold.** The module installs, appears on the admin Modules page
and adds a **Books** tab with an empty landing page. Nothing can be created
yet. The design for what comes next is in
[`dev_docs/2026-11-28-design.md`](dev_docs/2026-11-28-design.md).

## Installation

Add the dependency to the host app's `mix.exs`:

```elixir
{:phoenix_kit_books, path: "../phoenix_kit_books"}
```

Run `mix deps.get`. PhoenixKit discovers the module on its own: there is no
config line and no route to add. Enable **Books** on the admin Modules page
and the tab appears in the sidebar at `/admin/books`.

Requires `phoenix_kit` `>= 3.5.0 and < 4.0.0`.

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
