defmodule SosBharat.DataCase do
  @moduledoc "Test case for contexts: SQL sandbox, Mox stubs, Oban testing helpers."
  use ExUnit.CaseTemplate

  using do
    quote do
      alias SosBharat.Repo
      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import SosBharat.DataCase
      import SosBharat.Factory
      import Mox
      use Oban.Testing, repo: SosBharat.Repo
    end
  end

  setup tags do
    SosBharat.DataCase.setup_sandbox(tags)
    Mox.set_mox_from_context(tags)
    SosBharat.Stubs.stub_all()
    Mox.verify_on_exit!(tags)
    :ok
  end

  def setup_sandbox(tags) do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(SosBharat.Repo, shared: not tags[:async])
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
  end

  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
