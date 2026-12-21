defmodule SosBharatWeb.ContactController do
  use SosBharatWeb, :controller
  alias SosBharat.{RateLimit, Repo, Safety}
  alias SosBharat.Safety.EmergencyContact

  def index(conn, _),
    do: json(conn, %{data: Enum.map(Safety.list_contacts(me(conn)), &Views.contact/1)})

  def create(conn, params) do
    with :ok <- RateLimit.check(:contacts, me(conn).id),
         {:ok, c} <- Safety.create_contact(me(conn), params),
         do: created(conn, Views.contact(c))
  end

  def update(conn, %{"id" => id} = params) do
    with {:ok, c} <- fetch(conn, id, :update_contact),
         {:ok, c} <- Safety.update_contact(c, params),
         do: json(conn, Views.contact(c))
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, c} <- fetch(conn, id, :delete_contact),
         {:ok, _} <- Safety.delete_contact(c),
         do: no_content(conn)
  end

  # §8.1: the people who let me raise an SOS for them.
  def trusted_by(conn, _) do
    rows = Safety.trusted_by(me(conn))

    checkins =
      SosBharat.Care.Checkins.status_for_viewer(me(conn).id, Enum.map(rows, & &1.user.id))

    json(conn, %{
      data:
        Enum.map(rows, &Map.put(Views.trusted_by(&1), :checkin, checkin(checkins[&1.user.id])))
    })
  end

  # §9.4: today's check-in of a person who put me on their notify list.
  defp checkin(nil), do: nil

  defp checkin(c) do
    %{
      status: c.status,
      ok_at: c.ok_at,
      window_start: c.window_start |> Time.to_string() |> String.slice(0, 5),
      deadline: c.deadline |> Time.to_string() |> String.slice(0, 5)
    }
  end

  def requests(conn, _),
    do: json(conn, %{data: Enum.map(Safety.contact_requests(me(conn)), &Views.contact_request/1)})

  def accept(conn, %{"id" => id}), do: respond(conn, id, "accepted")
  def decline(conn, %{"id" => id}), do: respond(conn, id, "declined")

  defp respond(conn, id, decision) do
    with {:ok, c} <- fetch(conn, id, :respond_contact_request),
         {:ok, c} <- Safety.respond_contact_request(me(conn), c.id, decision) do
      json(conn, Views.contact_request(Repo.preload(c, :user)))
    end
  end

  defp fetch(conn, id, action),
    do:
      load(
        Repo.get(EmergencyContact, int_id(id)) |> Repo.preload(:contact_user),
        &Policy.authorize(action, me(conn), &1)
      )
end
