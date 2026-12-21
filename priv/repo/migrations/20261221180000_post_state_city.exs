defmodule SosBharat.Repo.Migrations.PostStateCity do
  @moduledoc """
  docs/moderation.md §1: a post records its author's state and city when it is created. They are a
  moderator's city/state range. Existing posts are backfilled from their authors' current profile.
  """
  use Ecto.Migration

  def change do
    alter table(:posts) do
      add :state, :string, size: 60
      add :city, :string, size: 60
    end

    execute(
      """
      UPDATE posts p SET state = u.state, city = u.city
      FROM users u
      WHERE u.id = p.user_id AND p.state IS NULL
      """,
      ""
    )

    # City/state moderators list what is in their range.
    create index(:posts, ["lower(state)", "lower(city)", "inserted_at DESC"],
             name: :posts_state_city_index
           )
  end
end
