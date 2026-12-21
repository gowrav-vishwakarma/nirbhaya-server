defmodule SosBharatWeb.CallController do
  @moduledoc "1:1 calls: ICE servers (coturn shared-secret credentials) and call state."
  use SosBharatWeb, :controller
  alias SosBharat.{Media, RateLimit}

  def ice(conn, _), do: json(conn, Media.ice_servers(me(conn).id))

  def create(conn, params) do
    with :ok <- RateLimit.check(:calls, me(conn).id),
         {:ok, call} <- Media.create_call(me(conn), params) do
      created(conn, %{
        call: Media.call_payload(call, me(conn)),
        ice: Media.ice_servers(me(conn).id)
      })
    end
  end

  def accept(conn, %{"id" => id}), do: transition(conn, id, "accept")
  def decline(conn, %{"id" => id}), do: transition(conn, id, "decline")
  def finish(conn, %{"id" => id}), do: transition(conn, id, "end")

  defp transition(conn, id, action) do
    with {:ok, call} <-
           load(Media.get_call(int_id(id)), &Policy.authorize(:update_call, me(conn), &1)),
         {:ok, call} <- Media.transition_call(call, me(conn).id, action),
         do: json(conn, %{call: Media.call_payload(call)})
  end
end
