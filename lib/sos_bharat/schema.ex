defmodule SosBharat.Schema do
  @moduledoc "Common schema setup: microsecond UTC timestamps and changeset imports."

  defmacro __using__(_opts) do
    quote do
      use Ecto.Schema
      import Ecto.Changeset
      @timestamps_opts [type: :utc_datetime_usec]
    end
  end
end
