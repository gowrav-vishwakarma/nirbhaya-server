defmodule SosBharat.Accounts.User do
  @moduledoc "An app user. See docs/api.md §1 Accounts."
  use SosBharat.Schema

  alias SosBharat.Geo.Districts

  @age_groups ~w(under_13 girl_13_18 boy_13_18 woman_18_35 man_18_35 woman_35_plus man_35_plus
    senior_woman_60_plus senior_man_60_plus)
  @professions ~w(student freelancer onlineSeller handicraftMaker tailor beautician foodSeller
    artsMediaDesigner skilledTradesWorker shopOwner techITProfessional healthcareMedicalWorker
    socialWorker privateSectorEmployee governmentEmployee businessOwner housewife retired
    unemployed other doctor nurse mechanic)
  @social_keys ~w(instagram twitter facebook linkedin youtube telegram)
  # India's 36 states and union territories: the same list as the app's dropdown. City and state are
  # mandatory (profile_complete); the city is one of the state's districts (Geo.Districts) and they are a moderator's range (docs/moderation.md §1).
  @states [
    "Andaman and Nicobar Islands",
    "Andhra Pradesh",
    "Arunachal Pradesh",
    "Assam",
    "Bihar",
    "Chandigarh",
    "Chhattisgarh",
    "Dadra and Nagar Haveli and Daman and Diu",
    "Delhi",
    "Goa",
    "Gujarat",
    "Haryana",
    "Himachal Pradesh",
    "Jammu and Kashmir",
    "Jharkhand",
    "Karnataka",
    "Kerala",
    "Ladakh",
    "Lakshadweep",
    "Madhya Pradesh",
    "Maharashtra",
    "Manipur",
    "Meghalaya",
    "Mizoram",
    "Nagaland",
    "Odisha",
    "Puducherry",
    "Punjab",
    "Rajasthan",
    "Sikkim",
    "Tamil Nadu",
    "Telangana",
    "Tripura",
    "Uttar Pradesh",
    "Uttarakhand",
    "West Bengal"
  ]
  @state_by_key Map.new(@states, &{String.downcase(&1), &1})

  def age_groups, do: @age_groups
  def professions, do: @professions
  def states, do: @states

  @doc "Canonical state name for any capitalisation of a listed state, or nil."
  def canonical_state(name) when is_binary(name),
    do: Map.get(@state_by_key, name |> squish() |> String.downcase())

  def canonical_state(_), do: nil

  @doc "Trims a city and collapses inner whitespace (\"  New   Delhi \" -> \"New Delhi\")."
  def squish(text) when is_binary(text), do: text |> String.split() |> Enum.join(" ")
  def squish(nil), do: nil

  schema "users" do
    field :phone, :string
    field :name, :string
    field :email, :string
    field :avatar_key, :string
    field :age_group, :string
    field :dob, :date
    field :profession, :string
    field :city, :string
    field :state, :string
    # LGD code of `city` (a district of `state`): the moderators' range (docs/moderation.md).
    field :district_code, :integer
    field :pincode, :string
    field :locale, :string, default: "en"
    field :default_app, :string, default: "sos"
    field :role, :string, default: "user"
    field :status, :string, default: "active"
    field :is_volunteer, :boolean, default: true
    field :auto_notify_nearby, :boolean, default: true
    field :sos_share_video, :boolean, default: true
    field :sos_record, :boolean, default: false
    field :sos_silent_default, :boolean, default: false
    field :available_for_paid_service, :boolean, default: false
    # Public SOS ID (§6), stored normalised; also the referral code.
    field :sos_id, :string
    field :sos_id_rotated_at, :utc_datetime_usec
    field :show_full_name, :boolean, default: false
    field :share_phone_with_contacts, :boolean, default: false
    # §9.2: show my phone to the other side when a response to a post is accepted.
    belongs_to :referred_by, __MODULE__
    field :is_ambassador, :boolean, default: false
    field :ambassador_since, :utc_datetime_usec
    field :socials, :map, default: %{}
    field :daily_post_limit, :integer, default: 10
    field :daily_like_limit, :integer, default: 100
    field :daily_comment_limit, :integer, default: 100
    field :points, :integer, default: 0

    # Community moderation (docs/moderation.md): a moderator's mute, and the admin's promotion block.
    field :muted_until, :utc_datetime_usec
    field :mod_promotion_blocked, :boolean, default: false
    field :verified_at, :utc_datetime_usec
    field :last_seen_at, :utc_datetime_usec
    # Last known location (§8.2): only for trusted contacts raising an SOS; purged after 7 days.
    field :last_location, Geo.PostGIS.Geometry
    field :last_location_at, :utc_datetime_usec
    field :last_location_accuracy_m, :float
    field :deletion_reason, :string
    field :deletion_requested_at, :utc_datetime_usec
    field :delete_after, :utc_datetime_usec
    field :legacy_id, :integer
    timestamps()
  end

  def profile_changeset(user, attrs) do
    user
    |> cast(
      attrs,
      [:name, :email, :age_group, :dob, :profession, :city, :state, :pincode] ++
        [:locale, :default_app, :socials]
    )
    |> update_change(:name, &String.trim/1)
    |> validate_length(:name, min: 1, max: 100)
    |> validate_length(:email, max: 160)
    |> validate_format(:email, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/)
    |> validate_inclusion(:age_group, @age_groups)
    |> validate_inclusion(:profession, @professions)
    |> validate_place()
    |> validate_format(:pincode, ~r/^\d{6}$/)
    |> validate_inclusion(:locale, ~w(en hi gu))
    |> validate_inclusion(:default_app, ~w(sos news community))
    |> validate_change(:dob, fn :dob, dob ->
      if Date.compare(dob, Date.utc_today()) == :gt, do: [dob: "must be in the past"], else: []
    end)
    |> validate_change(:socials, fn :socials, socials ->
      bad =
        Enum.reject(socials, fn {k, v} ->
          k in @social_keys and (is_nil(v) or (is_binary(v) and String.length(v) <= 200))
        end)

      if bad == [], do: [], else: [socials: "has unknown keys or values that are too long"]
    end)
  end

  @doc "Normalises and checks city/state changes (profile and admin edits)."
  def validate_place(cs) do
    cs
    |> update_change(:city, &squish/1)
    |> update_change(:state, &(canonical_state(&1) || &1))
    |> validate_inclusion(:state, @states,
      message: "must be one of India's states or union territories"
    )
    |> no_clearing([:city, :state])
    |> validate_district()
  end

  # The city is a district of the state (LGD list), stored in its official spelling. Checked when
  # either changes, so a v2 user with a free-text city can still edit other fields.
  defp validate_district(%{valid?: true} = cs) do
    if Map.has_key?(cs.changes, :city) or Map.has_key?(cs.changes, :state) do
      state = get_field(cs, :state)

      case Districts.lookup(state, get_field(cs, :city)) do
        nil -> add_error(cs, :city, "must be a district of %{state}", state: state)
        d -> cs |> put_change(:city, d.name) |> put_change(:district_code, d.code)
      end
    else
      cs
    end
  end

  defp validate_district(cs), do: cs

  # City and state are mandatory once given: a PATCH may change them but not clear them. (Not
  # validate_required: users from v2 without them must still be able to change other fields.)
  defp no_clearing(cs, fields) do
    Enum.reduce(fields, cs, fn f, cs ->
      if Map.has_key?(cs.changes, f) and cs.changes[f] in [nil, ""],
        do: add_error(cs, f, "can't be blank", validation: :required),
        else: cs
    end)
  end

  def settings_changeset(user, attrs) do
    cast(user, attrs, [
      :is_volunteer,
      :auto_notify_nearby,
      :sos_share_video,
      :sos_record,
      :sos_silent_default,
      :available_for_paid_service,
      :show_full_name,
      :share_phone_with_contacts
    ])
  end

  def admin_changeset(user, attrs) do
    user
    |> cast(attrs, [:status, :daily_post_limit, :daily_like_limit, :daily_comment_limit, :role])
    |> validate_inclusion(:status, ~w(active blocked delete_requested))
    |> validate_inclusion(:role, ~w(user volunteer ambassador adviser))
    |> validate_number(:daily_post_limit, greater_than_or_equal_to: 0, less_than: 10_000)
    |> validate_number(:daily_like_limit, greater_than_or_equal_to: 0, less_than: 100_000)
    |> validate_number(:daily_comment_limit, greater_than_or_equal_to: 0, less_than: 100_000)
  end

  # City must be a listed district: users from v2 with a free-text city ("Bangalore") are sent back
  # to the profile step once to pick theirs.
  def profile_complete?(%__MODULE__{name: name, age_group: ag, city: city, state: state}),
    do:
      filled?(name) and is_binary(ag) and is_binary(city) and
        Districts.canonical(state, city) == city

  defp filled?(v), do: is_binary(v) and String.trim(v) != ""

  def community_allowed?(%__MODULE__{age_group: "under_13"}), do: false
  def community_allowed?(%__MODULE__{}), do: true

  @doc """
  The name other users see (§6.3): first name + last-name initial ("Priya S."), or the full
  name when the user opted in (`show_full_name`). Works on a `%User{}` or a map with `:name`.
  """
  def display_name(%{show_full_name: true, name: name}) when is_binary(name) and name != "",
    do: name

  def display_name(%{name: name}) when is_binary(name), do: short_name(name)
  def display_name(_), do: "Neighbour"

  @doc "First name only (SOS screens)."
  def first_name(%{name: name}) when is_binary(name) do
    case String.split(name) do
      [first | _] -> first
      [] -> "Neighbour"
    end
  end

  def first_name(_), do: "Neighbour"

  defp short_name(name) do
    case String.split(name) do
      [] -> "Neighbour"
      [first] -> first
      [first | rest] -> first <> " " <> String.first(List.last(rest)) <> "."
    end
  end
end
