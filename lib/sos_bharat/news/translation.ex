defmodule SosBharat.News.Translation do
  @moduledoc "A news item's title/body in another language."
  use SosBharat.Schema

  schema "news_translations" do
    belongs_to :news, SosBharat.News.Article
    field :language, :string
    field :title, :string
    field :body, :string, default: ""
    timestamps()
  end

  def changeset(t, attrs) do
    t
    |> cast(attrs, [:title, :body])
    |> validate_required([:title])
    |> validate_length(:title, min: 1, max: 300)
    |> validate_length(:body, max: 50_000)
  end
end
