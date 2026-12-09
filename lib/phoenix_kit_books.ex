defmodule PhoenixKitBooks do
  @moduledoc """
  Books module for PhoenixKit.

  A book is a set of Markdown chapters stored in Postgres, edited in the admin
  and typeset to PDF. The design is in `dev_docs/2026-11-28-design.md`; this
  module is the `PhoenixKit.Module` implementation a host app discovers.

  ## Installation

  Add to the parent app's `mix.exs`:

      {:phoenix_kit_books, "~> 0.1"}

  Or for local development:

      {:phoenix_kit_books, path: "../phoenix_kit_books"}

  Then run `mix deps.get`. Core finds the module from its `.beam` marker — no
  config line and no router edit. It appears on the admin Modules page, and
  once enabled, as a **Books** tab in the admin sidebar.

  ## Callbacks implemented

  The required five (`module_key/0`, `module_name/0`, `enabled?/0`,
  `enable_system/0`, `disable_system/0`) plus `version/0`,
  `permission_metadata/0`, `admin_tabs/0`, `migration_module/0` and
  `css_sources/0`. Every other
  `PhoenixKit.Module` callback keeps the default `use PhoenixKit.Module`
  provides.
  """

  use PhoenixKit.Module
  use Gettext, backend: PhoenixKitBooks.Gettext

  alias PhoenixKit.Dashboard.Tab
  alias PhoenixKit.Settings

  # Single-sourced from mix.exs, read at compile time, so a version bump is one
  # edit. The behaviour test asserts version/0 against Mix.Project.config().
  @version Mix.Project.config()[:version]

  @enabled_key "books_enabled"

  # ===========================================================================
  # Required callbacks
  # ===========================================================================

  @impl PhoenixKit.Module
  @doc "Unique key for this module: settings prefix, permission key, activity module."
  def module_key, do: "books"

  @impl PhoenixKit.Module
  @doc "Display name shown in the admin UI."
  def module_name, do: "Books"

  @impl PhoenixKit.Module
  @doc """
  Whether the module is currently enabled.

  Reads a DB-backed setting and never raises: any exception (database down,
  table missing) and a pool-checkout `:exit` both answer `false`, so callers
  need no startup-ordering special cases.
  """
  def enabled? do
    Settings.get_boolean_setting(@enabled_key, false)
  rescue
    _ -> false
  catch
    :exit, _ -> false
  end

  @impl PhoenixKit.Module
  @doc "Enables the module; the setting is recorded as owned by `module_key/0`."
  def enable_system do
    Settings.update_boolean_setting_with_module(@enabled_key, true, module_key())
  end

  @impl PhoenixKit.Module
  @doc "Disables the module."
  def disable_system do
    Settings.update_boolean_setting_with_module(@enabled_key, false, module_key())
  end

  # ===========================================================================
  # Optional callbacks
  # ===========================================================================

  @impl PhoenixKit.Module
  @doc "Version string, shown on the admin Modules page."
  def version, do: @version

  @impl PhoenixKit.Module
  @doc """
  Permission metadata for the roles/permissions matrix.

  The base key `"books"` means "may enter the module": every tab carries it
  and core's admin `on_mount` enforces it. The sub-permission is declared
  with the bare key `"manage"` and stored and checked as `"books.manage"`
  (`manage_permission/0`) with `PhoenixKit.Users.Auth.Scope.can?/2`.
  """
  def permission_metadata do
    %{
      key: module_key(),
      label: "Books",
      icon: "hero-book-open",
      description: "Write books as Markdown chapters and typeset them to PDF",
      gettext_backend: PhoenixKitBooks.Gettext,
      gettext_domain: "default",
      sub_permissions: [
        %{
          key: "manage",
          label: "Manage books",
          description: "Create, trash and administer any book, regardless of membership"
        }
      ]
    }
  end

  @doc "The composed key of the `manage` sub-permission, for `Scope.can?/2`."
  @spec manage_permission() :: String.t()
  def manage_permission, do: module_key() <> ".manage"

  @impl PhoenixKit.Module
  @doc """
  Admin sidebar tabs. Each tab's `live_view:` is also its route: core
  generates it inside the admin `live_session`.

  Sub-pages that should not show in the sidebar are added here as further
  tabs with `parent: :admin_books` and `visible: false`; their `path` may
  carry dynamic segments (`"books/:uuid"`).
  """
  def admin_tabs do
    [
      %Tab{
        id: :admin_books,
        label: "Books",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-book-open",
        path: "books",
        priority: 660,
        level: :admin,
        permission: module_key(),
        match: :prefix,
        group: :admin_modules,
        live_view: {PhoenixKitBooks.Web.BooksLive, :index}
      },
      %Tab{
        id: :admin_books_book,
        label: "Book",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-book-open",
        path: "books/:uuid",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.BookLive, :show}
      },
      %Tab{
        id: :admin_books_properties,
        label: "Book properties",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-adjustments-horizontal",
        path: "books/:uuid/properties",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.BookPropertiesLive, :edit}
      },
      %Tab{
        id: :admin_books_media,
        label: "Book media",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-photo",
        path: "books/:uuid/media",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.BookMediaLive, :show}
      },
      %Tab{
        id: :admin_books_formats,
        label: "Book formats",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-rectangle-stack",
        path: "books/:uuid/formats",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.BookFormatsLive, :show}
      },
      %Tab{
        id: :admin_books_cover,
        label: "Book cover",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-photo",
        path: "books/:uuid/cover",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.BookCoverLive, :show}
      },
      %Tab{
        id: :admin_books_pages,
        label: "Book pages",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-document",
        path: "books/:uuid/pages",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.BookPagesLive, :show}
      },
      %Tab{
        id: :admin_books_chapter,
        label: "Chapter",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-document-text",
        path: "books/:uuid/chapters/:chapter",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.ChapterLive, :edit}
      },
      %Tab{
        id: :admin_books_gallery,
        label: "Gallery",
        gettext_backend: PhoenixKitBooks.Gettext,
        gettext_domain: "default",
        icon: "hero-photo",
        path: "books/:uuid/galleries/:gallery",
        level: :admin,
        permission: module_key(),
        parent: :admin_books,
        visible: false,
        live_view: {PhoenixKitBooks.Web.GalleryLive, :edit}
      }
    ]
  end

  @doc """
  Pins every label declared as plain data as a gettext msgid.

  `permission_metadata/0` and `admin_tabs/0` hold their labels as string
  literals, which `mix gettext.extract` cannot see; core translates them at
  render time through each declaration's `gettext_backend`, and that lookup
  only resolves when the msgid is in this module's catalogue. Add a tab or
  rename a label and this list changes with it; a test compares the two.
  """
  @spec translatable_labels() :: [String.t()]
  def translatable_labels do
    [
      dgettext_noop("default", "Books"),
      dgettext_noop("default", "Book"),
      dgettext_noop("default", "Book properties"),
      dgettext_noop("default", "Book media"),
      dgettext_noop("default", "Book formats"),
      dgettext_noop("default", "Book pages"),
      dgettext_noop("default", "Book cover"),
      dgettext_noop("default", "Chapter"),
      dgettext_noop("default", "Gallery"),
      dgettext_noop("default", "Manage books")
    ]
  end

  @impl PhoenixKit.Module
  @doc """
  The versioned migration coordinator that creates and upgrades this module's
  tables. `mix phoenix_kit.update` runs it alongside core's own migrations.
  """
  def migration_module, do: PhoenixKitBooks.Migrations

  @impl PhoenixKit.Module
  @doc "OTP apps whose templates Tailwind scans for CSS classes."
  def css_sources, do: [:phoenix_kit_books]
end
