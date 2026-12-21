defmodule SosBharat.Community.Comment do
  @moduledoc "A comment on a post; `parent_id` makes it a reply (one level)."
  use SosBharat.Schema

  schema "comments" do
    belongs_to :post, SosBharat.Community.Post
    belongs_to :user, SosBharat.Accounts.User
    belongs_to :parent, __MODULE__
    field :body, :string
    field :likes_count, :integer, default: 0
    field :replies_count, :integer, default: 0
    field :status, :string, default: "active"
    timestamps()
  end

  def changeset(c, attrs) do
    c
    |> cast(attrs, [:body])
    |> validate_required([:body])
    |> update_change(:body, &String.trim/1)
    |> validate_length(:body, min: 1, max: 1000)
  end
end
