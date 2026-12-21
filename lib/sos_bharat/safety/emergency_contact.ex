defmodule SosBharat.Safety.EmergencyContact do
  @moduledoc "Someone a user wants alerted in an SOS. `contact_user_id` is set once that phone is on the app."
  use SosBharat.Schema

  schema "emergency_contacts" do
    belongs_to :user, SosBharat.Accounts.User
    belongs_to :contact_user, SosBharat.Accounts.User
    field :name, :string
    field :phone, :string
    field :relationship, :string
    field :priority, :integer, default: 0
    field :status, :string, default: "pending"
    field :is_primary, :boolean, default: false
    # "phone" (typed by the user) or "sos_id" (added by SOS ID; the phone stays hidden, §6.2).
    field :added_via, :string, default: "phone"
    # Set by the protected person (user_id) only (§8.1).
    field :can_raise_sos, :boolean, default: false
    field :share_last_location, :boolean, default: false
    timestamps()
  end

  def changeset(contact, attrs) do
    contact
    |> cast(attrs, [:name, :phone, :relationship, :priority, :is_primary])
    |> validate_required([:name, :phone])
    |> update_change(:name, &String.trim/1)
    |> validate_length(:name, min: 1, max: 100)
    |> validate_length(:relationship, max: 50)
    |> validate_number(:priority, greater_than_or_equal_to: 0, less_than: 100)
    |> SosBharat.Phone.validate(:phone)
    |> unique_constraint([:user_id, :phone], message: "is already one of your contacts")
  end
end
