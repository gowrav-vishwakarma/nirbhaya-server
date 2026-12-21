defmodule Mix.Tasks.Sos.SeedE2e do
  @shortdoc "Loads the deterministic e2e fixtures (never in production)"
  @moduledoc "See `SosBharat.E2E`. In the e2e container: `bin/sos_bharat eval 'SosBharat.E2E.release_seed()'`."
  use Mix.Task
  @requirements ["app.start"]

  @impl true
  def run(_args), do: SosBharat.E2E.seed()
end
