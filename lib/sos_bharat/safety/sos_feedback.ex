defmodule SosBharat.Safety.SosFeedback do
  @moduledoc "The person helped rates a responder (1..5)."
  use SosBharat.Schema

  schema "sos_feedback" do
    belongs_to :sos_event, SosBharat.Safety.SosEvent
    belongs_to :giver, SosBharat.Accounts.User
    belongs_to :receiver, SosBharat.Accounts.User
    field :rating, :integer
    field :text, :string
    timestamps()
  end

  def changeset(f, attrs) do
    f
    |> cast(attrs, [:rating, :text])
    |> validate_required([:rating])
    |> validate_number(:rating, greater_than_or_equal_to: 1, less_than_or_equal_to: 5)
    |> validate_length(:text, max: 1000)
  end
end
