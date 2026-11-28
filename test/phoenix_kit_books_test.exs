defmodule PhoenixKitBooksTest do
  use ExUnit.Case

  alias PhoenixKit.Dashboard.Tab
  alias PhoenixKit.Users.Permissions
  alias PhoenixKitBooks.Paths

  # `function_exported?/3` answers false for a module that is merely not
  # loaded, so a bare callback assertion fails intermittently under a random
  # seed and never when the file runs alone.
  setup_all do
    Code.ensure_loaded!(PhoenixKitBooks)
    :ok
  end

  describe "behaviour implementation" do
    test "implements PhoenixKit.Module" do
      behaviours =
        PhoenixKitBooks.__info__(:attributes)
        |> Keyword.get_values(:behaviour)
        |> List.flatten()

      assert PhoenixKit.Module in behaviours
    end

    test "has the @phoenix_kit_module attribute core's auto-discovery reads" do
      attrs = PhoenixKitBooks.__info__(:attributes)
      assert Keyword.get(attrs, :phoenix_kit_module) == [true]
    end
  end

  describe "required callbacks" do
    test "module_key/0 and module_name/0" do
      assert PhoenixKitBooks.module_key() == "books"
      assert PhoenixKitBooks.module_name() == "Books"
    end

    test "enabled?/0 answers a boolean and never raises" do
      # Without a database this is the rescue branch.
      assert is_boolean(PhoenixKitBooks.enabled?())
    end

    test "enable_system/0 and disable_system/0 are exported" do
      assert function_exported?(PhoenixKitBooks, :enable_system, 0)
      assert function_exported?(PhoenixKitBooks, :disable_system, 0)
    end
  end

  describe "version/0" do
    test "is the version in mix.exs" do
      assert PhoenixKitBooks.version() == Mix.Project.config()[:version]
    end
  end

  describe "permission_metadata/0" do
    test "carries the fields core reads, keyed by module_key/0" do
      meta = PhoenixKitBooks.permission_metadata()

      assert %{key: "books", label: "Books", icon: "hero-" <> _, description: description} = meta
      assert description != ""
      assert meta.key == PhoenixKitBooks.module_key()
    end

    test "declares the manage sub-permission under the base key" do
      assert %{sub_permissions: [sub]} = PhoenixKitBooks.permission_metadata()
      assert %{key: "manage", label: "Manage books", description: description} = sub
      assert description != ""

      # The key callers hand to Scope.can?/2 is the composed one.
      assert PhoenixKitBooks.manage_permission() == "books.manage"
    end

    test "core accepts the declaration and resolves the composed key to this module" do
      registered? = PhoenixKitBooks in PhoenixKit.ModuleRegistry.all_modules()
      unless registered?, do: :ok = PhoenixKit.ModuleRegistry.register(PhoenixKitBooks)

      on_exit(fn ->
        unless registered?, do: PhoenixKit.ModuleRegistry.unregister(PhoenixKitBooks)
      end)

      assert [%{key: "books.manage"}] = Permissions.sub_permissions_for("books")
      assert Permissions.parent_key("books.manage") == "books"
    end
  end

  describe "admin_tabs/0" do
    test "the main tab has every field core needs to route and gate it" do
      [main | _] = PhoenixKitBooks.admin_tabs()

      assert %Tab{} = main
      assert main.id == :admin_books
      assert main.label == "Books"
      assert main.path == "books"
      assert main.level == :admin
      assert main.group == :admin_modules
      assert main.permission == PhoenixKitBooks.module_key()
      assert main.live_view == {PhoenixKitBooks.Web.BooksLive, :index}
    end

    test "every tab is an :admin_ id, gated on the module key, with a hyphenated path" do
      [main | rest] = PhoenixKitBooks.admin_tabs()

      for tab <- [main | rest] do
        assert tab.id |> Atom.to_string() |> String.starts_with?("admin_books")
        assert tab.permission == PhoenixKitBooks.module_key()
        refute String.contains?(tab.path, "_")
      end

      for tab <- rest, do: assert(tab.parent == main.id)
    end
  end

  describe "css_sources/0" do
    test "names the OTP app" do
      assert PhoenixKitBooks.css_sources() == [:phoenix_kit_books]
    end
  end

  describe "callbacks left at their defaults" do
    test "no children, routes, migrations, settings tabs or JS yet" do
      assert PhoenixKitBooks.children() == []
      assert PhoenixKitBooks.route_module() == nil
      assert PhoenixKitBooks.migration_module() == nil
      assert PhoenixKitBooks.settings_tabs() == []
      assert PhoenixKitBooks.js_sources() == []
      assert %{enabled: _} = PhoenixKitBooks.get_config()
    end
  end

  describe "translated labels" do
    setup do
      previous = Gettext.get_locale(PhoenixKitBooks.Gettext)
      on_exit(fn -> Gettext.put_locale(PhoenixKitBooks.Gettext, previous) end)
      :ok
    end

    test "every tab and the permission entry name this module's backend" do
      for tab <- PhoenixKitBooks.admin_tabs() do
        assert tab.gettext_backend == PhoenixKitBooks.Gettext, "#{tab.id} has no backend"
        assert tab.gettext_domain == "default"
      end

      meta = PhoenixKitBooks.permission_metadata()
      assert meta.gettext_backend == PhoenixKitBooks.Gettext
      assert meta.gettext_domain == "default"
    end

    test "every label declared as data is pinned for the extractor" do
      meta = PhoenixKitBooks.permission_metadata()

      declared =
        Enum.map(PhoenixKitBooks.admin_tabs(), & &1.label) ++
          [meta.label | Enum.map(meta.sub_permissions, & &1.label)]

      assert Enum.sort(Enum.uniq(declared)) ==
               Enum.sort(PhoenixKitBooks.translatable_labels())
    end

    test "core's tab renderer translates the sidebar label through this backend" do
      [main | _] = PhoenixKitBooks.admin_tabs()

      Gettext.put_locale(PhoenixKitBooks.Gettext, "et")
      assert Tab.localized_label(main) == "Raamatud"

      Gettext.put_locale(PhoenixKitBooks.Gettext, "ru")
      assert Tab.localized_label(main) == "Книги"

      Gettext.put_locale(PhoenixKitBooks.Gettext, "en")
      assert Tab.localized_label(main) == "Books"
    end

    test "every extracted msgid resolves to a translation in et and ru" do
      # Enumerate from the template the extractor wrote, then ask the real
      # backend. `lgettext/5` answers `{:default, _}` for a msgid with no
      # translation — an empty msgstr, or a fuzzy one, which Gettext ignores.
      backend = PhoenixKitBooks.Gettext
      messages = Expo.PO.parse_file!("priv/gettext/default.pot").messages
      assert messages != []

      untranslated =
        for locale <- ~w(et ru), message <- messages, reduce: [] do
          acc ->
            msgid = IO.iodata_to_binary(message.msgid)

            result =
              case message do
                %Expo.Message.Plural{msgid_plural: plural} ->
                  plural = IO.iodata_to_binary(plural)
                  backend.lngettext(locale, "default", nil, msgid, plural, 5, %{})

                %Expo.Message.Singular{} ->
                  backend.lgettext(locale, "default", nil, msgid, %{})
              end

            if match?({:default, _}, result), do: [{locale, msgid} | acc], else: acc
        end

      assert untranslated == []
    end

    test "the package ships its catalogue" do
      assert "priv" in Mix.Project.config()[:package][:files]
    end
  end

  describe "Paths" do
    test "index/0 points at the books list" do
      assert String.ends_with?(Paths.index(), "/admin/books")
    end
  end
end
