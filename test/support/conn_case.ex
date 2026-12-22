defmodule SosBharatWeb.ConnCase do
  @moduledoc "Test case for controllers: a JSON conn from a random client IP, plus auth helpers."
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint SosBharatWeb.Endpoint
      use SosBharatWeb, :verified_routes
      import Plug.Conn
      import Phoenix.ConnTest
      import SosBharatWeb.ConnCase
      import SosBharat.Factory
      import Mox
      use Oban.Testing, repo: SosBharat.Repo
      alias SosBharat.Repo
    end
  end

  setup tags do
    SosBharat.DataCase.setup_sandbox(tags)
    Mox.set_mox_from_context(tags)
    SosBharat.Stubs.stub_all()
    Mox.verify_on_exit!(tags)
    test = self()
    on_exit(fn -> SosBharat.ApiContract.verify!(test) end)

    ip = {10, :rand.uniform(250), :rand.uniform(250), :rand.uniform(250)}

    conn =
      Phoenix.ConnTest.build_conn()
      |> Map.put(:remote_ip, ip)
      |> Plug.Conn.put_req_header("accept", "application/json")

    {:ok, conn: conn}
  end

  def auth(conn, user),
    do:
      Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> SosBharat.Factory.token(user))

  def admin_auth(conn, admin),
    do:
      Plug.Conn.put_req_header(
        conn,
        "authorization",
        "Bearer " <> SosBharat.Factory.admin_token(admin)
      )

  @doc "Asserts a problem+json response and returns its body."
  def problem(conn, status, code \\ nil) do
    assert conn.status == status, "expected #{status}, got #{conn.status}: #{conn.resp_body}"
    assert ["application/problem+json" <> _] = Plug.Conn.get_resp_header(conn, "content-type")
    body = Jason.decode!(conn.resp_body)
    if code, do: assert(body["code"] == code, "expected code #{code}, got #{body["code"]}")
    body
  end
end
