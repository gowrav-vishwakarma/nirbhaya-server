defmodule SosBharat.Community.Kinds do
  @moduledoc """
  Typed posts (docs/product-plan.md, "One typed post model"). The basic kinds (`post`,
  `business`, `testimonial`) have no `details`. Each typed kind validates its `details` with a
  module under `SosBharat.Community.Kinds.*` and may set `expires_at`.

  Creating a typed kind requires it in system_config `features.post_kinds` (a list; default
  job, help, classified, offer, request: §9.1). Civic kinds (alert, issue, event) stay off until
  v3.4. Job and help categories are data (`post_categories`, editable in admin).
  """
  alias SosBharat.Community.Kinds

  @basic ~w(post business testimonial)
  @typed %{
    "job" => Kinds.Job,
    "help" => Kinds.Help,
    "classified" => Kinds.Classified,
    "offer" => Kinds.Offer,
    "alert" => Kinds.Alert,
    "issue" => Kinds.Issue,
    "event" => Kinds.Event,
    "request" => Kinds.Request
  }
  @typed_order ~w(job help classified offer alert issue event request)

  def basic, do: @basic
  def typed, do: @typed_order
  def all, do: @basic ++ @typed_order

  @default_enabled ~w(job help classified offer request event)

  @doc "Typed kinds enabled now (system_config `features.post_kinds`)."
  def enabled_typed do
    case SosBharat.Settings.get("features.post_kinds", @default_enabled) do
      list when is_list(list) -> Enum.filter(@typed_order, &(&1 in list))
      _ -> @default_enabled
    end
  end

  @doc "Kinds shown in the feed when the client doesn't send `kinds`: one feed for everything (§9.6)."
  def feed_default, do: @basic ++ enabled_typed()

  @doc "May new posts of this kind be created now?"
  def enabled?(kind) when kind in @basic, do: true

  def enabled?(kind) when is_map_key(@typed, kind), do: kind in enabled_typed()

  def enabled?(_), do: false

  @doc """
  Validates `details` for `kind`. `ctx` has `:user`, `:now` and, on update, `:existing` (the
  stored details, whose server-side counters are kept). Returns `{:ok, %{details, expires_at,
  ...extra post changes}}` or an error tuple.
  """
  def prepare(kind, details, ctx) when is_map_key(@typed, kind) do
    mod = @typed[kind]
    params = details || %{}

    if is_map(params) do
      cs = mod.changeset(params, ctx.now)

      if cs.valid? do
        data = Ecto.Changeset.apply_changes(cs)

        with {:ok, extra} <- mod.post_changes(data, ctx) do
          server =
            Map.merge(
              mod.server_fields(),
              Map.take(ctx[:existing] || %{}, Map.keys(mod.server_fields()))
            )

          {:ok,
           Map.merge(extra, %{
             details: data |> Map.drop(mod.transient()) |> jsonify() |> Map.merge(server),
             expires_at: mod.expires_at(data, ctx.now)
           })}
        end
      else
        {:error, {:validation, errors(cs)}}
      end
    else
      {:error, {:validation, %{details: ["must be an object"]}}}
    end
  end

  def prepare(_kind, nil, _ctx), do: {:ok, %{details: %{}, expires_at: nil}}

  def prepare(_kind, details, _ctx) when details == %{},
    do: {:ok, %{details: %{}, expires_at: nil}}

  def prepare(_kind, _details, _ctx),
    do: {:error, {:validation, %{details: ["are only allowed for typed kinds"]}}}

  defp errors(cs) do
    cs
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Enum.reduce(opts, msg, fn {k, v}, acc ->
        String.replace(acc, "%{#{k}}", to_string(inspect_value(v)))
      end)
    end)
    |> Map.new(fn {k, v} -> {"details.#{k}", v} end)
  end

  defp inspect_value(v) when is_list(v), do: Enum.join(v, ", ")
  defp inspect_value(v), do: v

  defp jsonify(map) do
    map
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new(fn
      {k, %DateTime{} = v} -> {to_string(k), DateTime.to_iso8601(v)}
      {k, v} -> {to_string(k), v}
    end)
  end
end

defmodule SosBharat.Community.Kind do
  @moduledoc "Shared behaviour and helpers for typed post kinds."
  import Ecto.Changeset

  @callback changeset(map(), DateTime.t()) :: Ecto.Changeset.t()
  @callback server_fields() :: map()
  @callback expires_at(map(), DateTime.t()) :: DateTime.t() | nil
  @callback post_changes(map(), map()) :: {:ok, map()} | {:error, term()}
  @callback transient() :: [atom()]

  defmacro __using__(_) do
    quote do
      @behaviour SosBharat.Community.Kind
      import Ecto.Changeset
      import SosBharat.Community.Kind, only: [cast_details: 3, in_future: 3]

      @impl true
      def server_fields, do: %{}
      @impl true
      def expires_at(_data, _now), do: nil
      @impl true
      def post_changes(_data, _ctx), do: {:ok, %{}}
      @impl true
      def transient, do: []
      defoverridable server_fields: 0, expires_at: 2, post_changes: 2, transient: 0
    end
  end

  @doc "Casts `params` into a schemaless changeset of `types`; unknown keys are dropped."
  def cast_details(params, types, required) do
    {%{}, types}
    |> cast(params, Map.keys(types))
    |> validate_required(required)
  end

  @doc "The datetime field must be after `now` and at most `max_days` ahead."
  def in_future(cs, field, {now, max_days}) do
    validate_change(cs, field, fn ^field, at ->
      cond do
        DateTime.compare(at, now) != :gt -> [{field, "must be in the future"}]
        DateTime.diff(at, now) > max_days * 86_400 -> [{field, "must be within #{max_days} days"}]
        true -> []
      end
    end)
  end
end

defmodule SosBharat.Community.Kinds.Job do
  @moduledoc "`job`: a local job. Expires after 30 days."
  use SosBharat.Community.Kind

  @types ~w(daily_wage part_time full_time gig internship)
  @periods ~w(hour day week month fixed negotiable)

  @impl true
  def changeset(params, _now) do
    params
    |> cast_details(
      %{
        category: :string,
        type: :string,
        pay_amount_paise: :integer,
        pay_period: :string,
        openings: :integer,
        timings: :string,
        requirements: :string
      },
      [:category, :type, :pay_period]
    )
    |> validate_inclusion(:category, SosBharat.Community.ModerationLists.category_keys("job"))
    |> validate_inclusion(:type, @types)
    |> validate_inclusion(:pay_period, @periods)
    |> validate_number(:pay_amount_paise,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100_000_000
    )
    |> validate_number(:openings, greater_than_or_equal_to: 1, less_than_or_equal_to: 1000)
    |> validate_length(:timings, max: 100)
    |> validate_length(:requirements, max: 1000)
    |> then(fn cs ->
      if get_field(cs, :pay_period) != "negotiable" and is_nil(get_field(cs, :pay_amount_paise)),
        do: add_error(cs, :pay_amount_paise, "is required unless pay_period is negotiable"),
        else: cs
    end)
  end

  @impl true
  def expires_at(_data, now), do: DateTime.add(now, 30 * 86_400)
end

defmodule SosBharat.Community.Kinds.Help do
  @moduledoc "`help`: a non-emergency help request."
  use SosBharat.Community.Kind

  @blood_groups ~w(A+ A- B+ B- AB+ AB- O+ O-)

  @impl true
  def changeset(params, _now) do
    params
    |> cast_details(%{category: :string, urgency: :string, blood_group: :string}, [
      :category,
      :urgency
    ])
    |> validate_inclusion(:category, SosBharat.Community.ModerationLists.category_keys("help"))
    |> validate_inclusion(:urgency, ~w(low normal high critical))
    |> validate_inclusion(:blood_group, @blood_groups)
    |> then(fn cs ->
      if get_field(cs, :category) == "blood" and is_nil(get_field(cs, :blood_group)),
        do: add_error(cs, :blood_group, "is required for blood requests"),
        else: cs
    end)
  end

  # Urgent requests drop out after a day, others after three (§9.1).
  @impl true
  def expires_at(%{urgency: u}, now) when u in ["high", "critical"], do: DateTime.add(now, 86_400)
  def expires_at(_data, now), do: DateTime.add(now, 3 * 86_400)
end

defmodule SosBharat.Community.Kinds.Classified do
  @moduledoc "`classified`: sell, give away or lend."
  use SosBharat.Community.Kind

  @impl true
  def changeset(params, _now) do
    params
    |> cast_details(%{mode: :string, price_paise: :integer}, [:mode])
    |> validate_inclusion(:mode, ~w(sell give lend))
    |> validate_number(:price_paise,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100_000_000
    )
    |> then(fn cs ->
      if get_field(cs, :mode) == "give" and get_field(cs, :price_paise) not in [nil, 0],
        do: add_error(cs, :price_paise, "must be empty for giveaways"),
        else: cs
    end)
  end

  @impl true
  def expires_at(_data, now), do: DateTime.add(now, 30 * 86_400)
end

defmodule SosBharat.Community.Kinds.Offer do
  @moduledoc "`offer`: a time-limited deal from my shop. Expires at `valid_until`."
  use SosBharat.Community.Kind
  import Ecto.Query

  @impl true
  def changeset(params, now) do
    params
    |> cast_details(%{valid_until: :utc_datetime_usec, shop_id: :integer}, [
      :valid_until,
      :shop_id
    ])
    |> in_future(:valid_until, {now, 90})
  end

  @impl true
  def expires_at(%{valid_until: at}, _now), do: at

  # shop_id goes to posts.shop_id, not into details.
  @impl true
  def transient, do: [:shop_id]

  @impl true
  def post_changes(%{shop_id: sid}, %{user: user}) do
    shop =
      SosBharat.Repo.one(
        from s in SosBharat.Commerce.Shop,
          where: s.id == ^sid and s.user_id == ^user.id and s.status == "active"
      )

    if shop,
      do:
        {:ok,
         %{
           shop_id: shop.id,
           business_category: shop.category,
           whatsapp: SosBharat.Commerce.Shop.public_whatsapp(shop)
         }},
      else: {:error, {:validation, %{"details.shop_id" => ["must be your active shop"]}}}
  end
end

defmodule SosBharat.Community.Kinds.Alert do
  @moduledoc "`alert`: a neighbourhood alert. Expires after `expires_in_hours` (6–24, default 12)."
  use SosBharat.Community.Kind

  @impl true
  def changeset(params, _now) do
    params
    |> cast_details(%{category: :string, expires_in_hours: :integer}, [:category])
    |> validate_inclusion(
      :category,
      ~w(power_cut water_supply road_blocked scam suspicious_activity weather other)
    )
    |> validate_number(:expires_in_hours, greater_than_or_equal_to: 6, less_than_or_equal_to: 24)
  end

  @impl true
  def transient, do: [:expires_in_hours]

  @impl true
  def server_fields, do: %{"confirmations" => 0}

  @impl true
  def expires_at(data, now), do: DateTime.add(now, (data[:expires_in_hours] || 12) * 3600)
end

defmodule SosBharat.Community.Kinds.Issue do
  @moduledoc "`issue`: a civic issue (pothole, streetlight, …)."
  use SosBharat.Community.Kind

  @impl true
  def changeset(params, _now) do
    params
    |> cast_details(%{category: :string, status: :string}, [:category])
    |> validate_inclusion(
      :category,
      ~w(pothole streetlight garbage water_logging drainage water_supply stray_animals other)
    )
    |> validate_inclusion(:status, ~w(open reported fixed))
    |> then(&if(get_field(&1, :status), do: &1, else: put_change(&1, :status, "open")))
  end

  @impl true
  def server_fields, do: %{"upvotes" => 0}
end

defmodule SosBharat.Community.Kinds.Event do
  @moduledoc "`event`: a meetup or drive. Expires at `ends_at`."
  use SosBharat.Community.Kind

  @impl true
  def changeset(params, now) do
    params
    |> cast_details(
      %{
        starts_at: :utc_datetime_usec,
        ends_at: :utc_datetime_usec,
        venue: :string,
        capacity: :integer
      },
      [:starts_at, :ends_at, :venue]
    )
    |> in_future(:starts_at, {now, 365})
    |> validate_length(:venue, min: 2, max: 200)
    |> validate_number(:capacity, greater_than_or_equal_to: 1, less_than_or_equal_to: 100_000)
    |> then(fn cs ->
      {s, e} = {get_field(cs, :starts_at), get_field(cs, :ends_at)}

      cond do
        is_nil(s) or is_nil(e) ->
          cs

        DateTime.compare(e, s) != :gt ->
          add_error(cs, :ends_at, "must be after starts_at")

        DateTime.diff(e, s) > 7 * 86_400 ->
          add_error(cs, :ends_at, "must be within 7 days of starts_at")

        true ->
          cs
      end
    end)
  end

  @impl true
  def server_fields, do: %{"rsvp_count" => 0}

  @impl true
  def expires_at(%{ends_at: at}, _now), do: at
end

defmodule SosBharat.Community.Kinds.Request do
  @moduledoc "`request`: \"Looking for …\" (ask the neighbourhood). Expires after 7 days."
  use SosBharat.Community.Kind

  @impl true
  def changeset(params, _now) do
    params
    |> cast_details(%{wanted_text: :string, category: :string}, [:wanted_text])
    |> validate_length(:wanted_text, min: 2, max: 300)
    |> validate_inclusion(:category, SosBharat.Catalog.category_values())
  end

  @impl true
  def expires_at(_data, now), do: DateTime.add(now, 7 * 86_400)
end
