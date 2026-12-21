defmodule SosBharat.Repo.Migrations.CreateExtensionsAndOban do
  use Ecto.Migration

  def up do
    execute "CREATE EXTENSION IF NOT EXISTS postgis"
    Oban.Migration.up(version: 14)
  end

  def down do
    Oban.Migration.down(version: 1)
    execute "DROP EXTENSION IF EXISTS postgis"
  end
end
