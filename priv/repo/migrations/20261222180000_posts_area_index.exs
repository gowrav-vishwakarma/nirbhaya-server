defmodule SosBharat.Repo.Migrations.PostsAreaIndex do
  use Ecto.Migration

  # The feed reads the newest posts of each ~5 km area (the first 5 letters of the cell).
  def up do
    execute("""
    CREATE INDEX posts_active_area_index ON posts (left(cell, 5), inserted_at DESC, id DESC)
    WHERE status = 'active'
    """)
  end

  def down, do: execute("DROP INDEX posts_active_area_index")
end
