defmodule PhoenixKitBooks.Test.Router do
  @moduledoc """
  Minimal Router used by the LiveView test suite. Routes match the URLs
  produced by `PhoenixKitBooks.Paths` so `live/2` calls in tests
  work with exactly the same URLs the LiveViews push themselves to.

  `PhoenixKit.Utils.Routes.path/1` defaults to no URL prefix when the
  `phoenix_kit_settings` table is unavailable. Since core 2.62 it also emits
  no locale segment on a single-language site, which the test database is, so
  our base is `/admin/books`. (A multilingual host that serves its
  primary language with a prefix still gets `/en/admin/...`.)
  """

  use Phoenix.Router

  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
    plug(:fetch_live_flash)
    plug(:put_root_layout, {PhoenixKitBooks.Test.Layouts, :root})
    plug(:protect_from_forgery)
  end

  scope "/" do
    get("/file/:file_uuid/:variant/:token", PhoenixKitWeb.FileController, :show)
  end

  # The prefixless base is where `Paths.*` land on a single-language site. The
  # `/en` base is the same pages as a multilingual host serves them; it is a
  # separate live_session, so a patch does not cross between the two.
  for {base, session} <- [
        {"/admin/books", :books_test},
        {"/en/admin/books", :books_test_locale}
      ] do
    scope base, PhoenixKitBooks.Web do
      pipe_through(:browser)

      live_session session,
        layout: {PhoenixKitBooks.Test.Layouts, :app},
        on_mount: {PhoenixKitBooks.Test.Hooks, :assign_scope} do
        live("/", BooksLive, :index)
        live("/:uuid", BookLive, :show)
        live("/:uuid/properties", BookPropertiesLive, :edit)
        live("/:uuid/media", BookMediaLive, :show)
        live("/:uuid/cover", BookCoverLive, :show)
        live("/:uuid/formats", BookFormatsLive, :show)
        live("/:uuid/pages", BookPagesLive, :show)
        live("/:uuid/galleries/:gallery", GalleryLive, :edit)
        live("/:uuid/chapters/:chapter", ChapterLive, :edit)
      end
    end
  end
end
