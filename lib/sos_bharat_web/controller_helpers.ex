defmodule SosBharatWeb.ControllerHelpers do
  @moduledoc "Small helpers shared by controllers."
  import Plug.Conn
  import Phoenix.Controller

  def ip(conn), do: SosBharatWeb.Plugs.RemoteIp.ip_string(conn)
  def me(conn), do: conn.assigns[:current_user]
  def admin(conn), do: conn.assigns[:current_admin]

  def created(conn, data), do: conn |> put_status(201) |> json(data)

  @doc "Every admin response that shows users' phone numbers is written to the audit log (§6.3)."
  def audit_phone_view(conn, endpoint, user_ids) do
    ids = user_ids |> List.wrap() |> Enum.reject(&is_nil/1) |> Enum.uniq()

    if ids != [] do
      target = if match?([_], ids), do: {:user, hd(ids)}, else: nil

      SosBharat.AuditLog.record(
        {:admin, conn.assigns[:current_admin].id},
        "phone.viewed",
        target,
        %{endpoint: endpoint, user_ids: Enum.take(ids, 200)},
        ip(conn)
      )
    end

    conn
  end

  def no_content(conn), do: send_resp(conn, 204, "")

  @doc "JSON with a strong ETag; answers 304 when `If-None-Match` matches."
  def etag_json(conn, data, max_age \\ 60, extra \\ %{}) do
    tagged = Jason.encode!(data)
    body = if extra == %{}, do: tagged, else: Jason.encode!(Map.merge(data, extra))

    etag =
      ~s("#{:crypto.hash(:sha256, tagged) |> Base.url_encode64(padding: false) |> binary_part(0, 22)}")

    conn =
      conn
      |> put_resp_header("etag", etag)
      |> put_resp_header("cache-control", "public, max-age=#{max_age}")

    if etag in get_req_header(conn, "if-none-match") do
      send_resp(conn, 304, "")
    else
      conn |> put_resp_content_type("application/json") |> send_resp(200, body)
    end
  end

  @doc "Fetches a resource with `fun` and checks the policy; 404 when missing."
  def load(nil, _), do: {:error, :not_found}
  def load({:error, _} = e, _), do: e
  def load({:ok, r}, check), do: load(r, check)
  def load(resource, check), do: with(:ok <- check.(resource), do: {:ok, resource})

  def int_id(v) do
    case Integer.parse(to_string(v)) do
      {i, ""} when i > 0 -> i
      _ -> 0
    end
  end
end
