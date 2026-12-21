defmodule SosBharatWeb.ChannelCase do
  @moduledoc "Test case for channels."
  use ExUnit.CaseTemplate

  using do
    quote do
      import Phoenix.ChannelTest
      import SosBharatWeb.ChannelCase
      import SosBharat.Factory
      use Oban.Testing, repo: SosBharat.Repo
      @endpoint SosBharatWeb.Endpoint
    end
  end

  setup tags do
    SosBharat.DataCase.setup_sandbox(tags)
    Mox.set_mox_from_context(tags)
    SosBharat.Stubs.stub_all()
    :ok
  end
end
