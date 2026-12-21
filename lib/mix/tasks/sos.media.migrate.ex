defmodule Mix.Tasks.Sos.Media.Migrate do
  @shortdoc "Copies all media to another storage profile, then switches to it"
  @moduledoc """
      mix sos.media.migrate --to <profile>

  Copies every key the database references from the active storage profile to `<profile>`
  (saved in admin → System → Storage), then makes it active. Keys missing at the source are
  recorded and served as null. Safe to re-run.
  """
  use Mix.Task

  @requirements ["app.start"]

  @impl true
  def run(args) do
    {opts, _} = OptionParser.parse!(args, strict: [to: :string])
    to = opts[:to] || Mix.raise("usage: mix sos.media.migrate --to <profile>")

    case SosBharat.Media.Migration.check(to) do
      {:ok, from, to_profile} ->
        SosBharat.Media.Migration.queue(from, to_profile, :system)
        {:ok, state} = SosBharat.Media.Migration.run(to)

        Mix.shell().info(
          "#{state["status"]}: #{state["copied"]}/#{state["total"]} copied, " <>
            "#{state["missing"]} missing, #{state["failed"]} failed"
        )

        if state["status"] != "done", do: exit({:shutdown, 1})

      {:error, reason} ->
        Mix.raise("can't migrate: #{inspect(reason)}")
    end
  end
end
