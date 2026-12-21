defmodule SosBharat.Community.Category do
  @moduledoc "A post category per kind (job, help), with names in en/hi/gu. Edited in admin (§9.7)."
  use SosBharat.Schema

  @kinds ~w(job help)
  @langs ~w(en hi gu)

  schema "post_categories" do
    field :kind, :string
    field :key, :string
    field :names, :map, default: %{}
    field :position, :integer, default: 0
    field :active, :boolean, default: true
    timestamps()
  end

  def kinds, do: @kinds

  def changeset(cat, attrs) do
    cat
    |> cast(attrs, [:kind, :key, :names, :position, :active])
    |> validate_required([:kind, :key, :names])
    |> validate_inclusion(:kind, @kinds)
    |> validate_format(:key, ~r/^[a-z][a-z0-9_]{1,39}$/,
      message: "use 2–40 lowercase letters, digits or underscores"
    )
    |> validate_number(:position, greater_than_or_equal_to: 0, less_than: 1000)
    |> validate_change(:names, fn :names, names ->
      cond do
        not is_map(names) ->
          [names: "must be an object"]

        not is_binary(names["en"]) or String.trim(names["en"]) == "" ->
          [names: "needs an English name"]

        Enum.any?(names, fn {k, v} ->
          k not in @langs or not is_binary(v) or String.length(v) > 60
        end) ->
          [names: "only en, hi and gu, each at most 60 characters"]

        true ->
          []
      end
    end)
    |> unique_constraint([:kind, :key], message: "already exists for this kind")
  end
end
