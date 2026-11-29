defmodule PhoenixKitBooks.Test.MigrateBooks do
  @moduledoc """
  Runs this module's own versioned chain in the test database, the way a
  host's generated migration does (`mix phoenix_kit.update`).
  """
  use Ecto.Migration

  def up, do: PhoenixKitBooks.Migrations.up()
  def down, do: PhoenixKitBooks.Migrations.down()
end
