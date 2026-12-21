defmodule SosBharat.Care.CheckinSchedule do
  @moduledoc """
  Daily check-in (§9.4): "I'm OK" between `window_start` and `deadline` (IST) on `days`
  (ISO weekdays, 1 = Monday). Missing it alerts `notify_contact_ids` (the person's own
  emergency contacts who use the app).
  """
  use SosBharat.Schema

  @primary_key {:user_id, :id, autogenerate: false}
  schema "checkin_schedules" do
    field :enabled, :boolean, default: true
    field :window_start, :time
    field :deadline, :time
    field :days, {:array, :integer}, default: [1, 2, 3, 4, 5, 6, 7]
    field :notify_contact_ids, {:array, :integer}, default: []
    field :share_last_location, :boolean, default: false
    field :paused_until, :date
    timestamps()
  end

  @fields [
    :enabled,
    :window_start,
    :deadline,
    :days,
    :notify_contact_ids,
    :share_last_location,
    :paused_until
  ]

  def changeset(s, attrs) do
    s
    |> cast(attrs, @fields)
    |> validate_required([:window_start, :deadline, :days])
    |> validate_window()
    |> validate_change(:days, fn :days, days ->
      if days != [] and Enum.all?(days, &(&1 in 1..7)),
        do: [],
        else: [days: "pick at least one day (1 = Monday … 7 = Sunday)"]
    end)
    |> update_change(:days, &(&1 |> Enum.uniq() |> Enum.sort()))
    |> update_change(:notify_contact_ids, &Enum.uniq/1)
  end

  @doc "The deadline must be 30 min to 12 h after the window starts, on the same day."
  def validate_window(cs) do
    with %Time{} = s <- get_field(cs, :window_start),
         %Time{} = d <- get_field(cs, :deadline) do
      gap = Time.diff(d, s)

      if gap >= 30 * 60 and gap <= 12 * 3600,
        do: cs,
        else: add_error(cs, :deadline, "must be 30 minutes to 12 hours after the window starts")
    else
      _ -> cs
    end
  end
end
