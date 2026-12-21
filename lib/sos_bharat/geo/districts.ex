defmodule SosBharat.Geo.Districts do
  @moduledoc """
  India's districts (Local Government Directory), compiled from `priv/data/lgd_districts.csv`.

  A user's `city` is one of the districts of their `state`: the profile picks it from this list, and it
  its LGD code is the moderation range (docs/moderation.md §1). To update, replace the CSV and redeploy.
  """

  @path Path.expand("../../../priv/data/lgd_districts.csv", __DIR__)
  @external_resource @path

  @rows @path
        |> File.read!()
        |> String.split(["\r\n", "\n"], trim: true)
        |> Enum.map(&String.trim/1)
        |> Enum.reject(&(String.starts_with?(&1, "#") or String.starts_with?(&1, "lgd_code,")))
        |> Enum.map(fn line ->
          [code, state, name] = String.split(line, ",")
          %{code: String.to_integer(code), state: state, name: name}
        end)

  @by_state @rows
            |> Enum.group_by(& &1.state, &%{code: &1.code, name: &1.name})
            |> Map.new(fn {s, ds} -> {s, Enum.sort_by(ds, & &1.name)} end)

  @canonical Map.new(@rows, &{{String.downcase(&1.state), String.downcase(&1.name)}, &1})
  @by_code Map.new(@rows, &{&1.code, &1})

  @doc "Districts of a state (canonical state name), sorted by name: `[%{code, name}]`."
  def for_state(state) when is_binary(state), do: Map.get(@by_state, state, [])
  def for_state(_), do: []

  @doc "The district's official spelling if `name` is a district of `state` (any case), else nil."
  def canonical(state, name), do: with(%{name: n} <- lookup(state, name), do: n)

  @doc "`%{code, state, name}` for a district of `state` (any case), else nil."
  def lookup(state, name) when is_binary(state) and is_binary(name),
    do: Map.get(@canonical, {String.downcase(state), String.downcase(name)})

  def lookup(_, _), do: nil

  @doc "`%{code, state, name}` for an LGD district code, else nil."
  def by_code(code) when is_integer(code), do: Map.get(@by_code, code)
  def by_code(_), do: nil

  @doc "Every district: `[%{code, state, name}]`."
  def all, do: @rows

  def count, do: length(@rows)
end
