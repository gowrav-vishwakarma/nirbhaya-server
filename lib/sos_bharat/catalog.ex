defmodule SosBharat.Catalog do
  @moduledoc "Static business categories (priv/business_categories.json, from v2)."

  @external_resource Path.expand("../../priv/business_categories.json", __DIR__)
  @categories @external_resource |> File.read!() |> Jason.decode!()
  @values for g <- @categories, o <- g["options"], do: o["value"]

  def business_categories, do: @categories
  def category_values, do: @values
end
