defmodule SosBharat.Repo.Migrations.MediaMissingKeys do
  @moduledoc "Keys a media migration couldn't find in storage; the API returns null for them."
  use Ecto.Migration

  def change do
    create table(:media_missing_keys, primary_key: false) do
      add :key, :text, primary_key: true
      add :profile, :string, size: 40
      add :detected_at, :utc_datetime_usec, null: false
    end
  end
end
