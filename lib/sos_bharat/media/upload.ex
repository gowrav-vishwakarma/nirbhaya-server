defmodule SosBharat.Media.Upload do
  @moduledoc "A presigned upload slot. Must be completed before it can be attached to anything."
  use SosBharat.Schema

  schema "uploads" do
    belongs_to :user, SosBharat.Accounts.User
    field :key, :string
    field :purpose, :string
    field :content_type, :string
    field :size, :integer
    field :status, :string, default: "pending"
    timestamps()
  end
end
