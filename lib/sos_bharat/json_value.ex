defmodule SosBharat.JsonValue do
  @moduledoc "Ecto type for a jsonb column holding any JSON value (object, array, string, number, bool)."
  use Ecto.Type

  def type, do: :map
  def cast(value), do: {:ok, value}
  def load(value), do: {:ok, value}
  def dump(value), do: {:ok, value}
  def embed_as(_), do: :dump
end
