defmodule SosBharat.News.Article do
  @moduledoc "A news item (admin-written or imported from RSS / mediastack)."
  use SosBharat.Schema

  schema "news" do
    field :source, :string, default: "admin"
    field :source_url, :string
    field :title, :string
    field :body, :string, default: ""
    field :image_url, :string
    field :categories, {:array, :string}, default: []
    field :is_indian, :boolean, default: true
    field :is_emergency, :boolean, default: false
    field :language, :string, default: "en"
    field :status, :string, default: "active"
    field :published_at, :utc_datetime_usec
    has_many :translations, SosBharat.News.Translation, foreign_key: :news_id
    timestamps()
  end

  def changeset(a, attrs) do
    a
    |> cast(attrs, [
      :title,
      :body,
      :image_url,
      :categories,
      :is_indian,
      :is_emergency,
      :language,
      :status,
      :published_at,
      :source_url
    ])
    |> validate_required([:title])
    |> validate_length(:title, min: 1, max: 300)
    |> validate_length(:body, max: 50_000)
    |> validate_length(:image_url, max: 2000)
    |> validate_format(:image_url, ~r{^https?://})
    |> validate_length(:categories, max: 10)
    |> validate_format(:language, ~r/^[a-z]{2}$/)
    |> validate_inclusion(:status, ~w(active archived))
    |> unique_constraint(:source_url)
  end
end
