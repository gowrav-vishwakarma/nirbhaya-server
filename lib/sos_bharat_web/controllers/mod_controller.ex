defmodule SosBharatWeb.ModController do
  @moduledoc """
  The app's Moderate section for community moderators (docs/moderation.md §6). Every call checks
  the right, the range (district_code / state equality), today's cap and `moderation.enabled` in
  `SosBharat.Moderation`. Community moderators never use the admin console.
  """
  use SosBharatWeb, :controller
  alias SosBharat.{Moderation, Repo}

  def me(conn, _), do: json(conn, Moderation.me(me(conn)))

  def reports(conn, params) do
    with {:ok, rows, next} <- Moderation.list_reports(me(conn), params),
         do: json(conn, Views.page(rows, next, &Views.report/1))
  end

  def resolve_report(conn, %{"id" => id} = params) do
    with {:ok, a} <- Moderation.resolve_report(me(conn), id, params["action"], params["reason"]),
         do: json(conn, Views.mod_action(Repo.preload(a, :user)))
  end

  def remove_comment(conn, %{"id" => id} = params) do
    with {:ok, a} <- Moderation.remove_comment(me(conn), id, params["reason"]),
         do: json(conn, Views.mod_action(Repo.preload(a, :user)))
  end

  def hold_post(conn, %{"id" => id} = params) do
    with {:ok, a} <- Moderation.hold_post(me(conn), id, params["reason"]),
         do: json(conn, Views.mod_action(Repo.preload(a, :user)))
  end

  def mute_user(conn, %{"id" => id} = params) do
    with {:ok, a} <- Moderation.mute_user(me(conn), id, params["hours"], params["reason"]),
         do: json(conn, Views.mod_action(Repo.preload(a, :user)))
  end

  def flag_moderator(conn, %{"id" => id} = params) do
    with {:ok, a} <- Moderation.flag_moderator(me(conn), id, params["reason"]),
         do: json(conn, Views.mod_action(Repo.preload(a, :user)))
  end

  def actions(conn, params) do
    with {:ok, rows, next} <- Moderation.list_actions(me(conn), params),
         do: json(conn, Views.page(rows, next, &Views.mod_action/1))
  end

  def reverse(conn, %{"id" => id} = params) do
    with {:ok, a} <- Moderation.reverse(me(conn), id, params["reason"]),
         do: json(conn, Views.mod_action(Repo.preload(a, :user)))
  end
end
