defmodule SosBharatWeb.Admin.ModeratorsController do
  @moduledoc """
  Admin: community moderators and their nominations (docs/moderation.md §4–5). Global admins
  with `moderators.manage` only.
  """
  use SosBharatWeb, :controller
  alias SosBharat.Moderation
  alias SosBharat.Moderation.Admin, as: Mods

  defp permit(conn), do: Policy.authorize(:admin, admin(conn), "moderators.manage")

  def index(conn, params) do
    with :ok <- permit(conn),
         {:ok, rows, next} <- Mods.list(params),
         do: json(conn, Views.page(rows, next, &Views.moderator/1))
  end

  def show(conn, %{"id" => id}) do
    with :ok <- permit(conn), {:ok, row} <- Mods.get(id), do: json(conn, Views.moderator(row))
  end

  def create(conn, params) do
    with :ok <- permit(conn),
         {:ok, row} <- Mods.appoint(admin(conn), params),
         do: created(conn, Views.moderator(row))
  end

  def update(conn, %{"id" => id} = params) do
    with :ok <- permit(conn),
         {:ok, row} <- Mods.update(admin(conn), id, params),
         do: json(conn, Views.moderator(row))
  end

  def reapply(conn, %{"rank" => rank}) do
    with :ok <- permit(conn),
         {:ok, res} <- Mods.reapply_rank(admin(conn), rank),
         do: json(conn, res)
  end

  def promotion_block(conn, %{"user_id" => uid} = params) do
    with :ok <- permit(conn),
         {:ok, res} <- Mods.block_promotion(admin(conn), uid, params["blocked"]),
         do: json(conn, res)
  end

  def settings(conn, _) do
    with :ok <- permit(conn) do
      json(conn, %{
        enabled: Moderation.enabled?(),
        auto_promote: Moderation.auto_promote?(),
        ranks: Moderation.rank_templates(),
        thresholds: Moderation.thresholds(),
        auto_suspend: Moderation.auto_suspend_settings(),
        rights: Moderation.rights_catalogue()
      })
    end
  end

  def actions(conn, params) do
    with :ok <- permit(conn),
         {:ok, rows, next} <- Mods.list_actions(params),
         do: json(conn, Views.page(rows, next, &Views.mod_action/1))
  end

  def reverse(conn, %{"id" => id} = params) do
    with :ok <- permit(conn),
         {:ok, a} <- Moderation.reverse({:admin, admin(conn)}, id, params["reason"]),
         do: json(conn, Views.mod_action(SosBharat.Repo.preload(a, :user)))
  end

  def nominations(conn, params) do
    with :ok <- permit(conn),
         {:ok, rows, next} <- Mods.list_nominations(params),
         do: json(conn, Views.page(rows, next, &Views.nomination/1))
  end

  def approve(conn, %{"id" => id} = params) do
    with :ok <- permit(conn),
         {:ok, g} <- Mods.approve(admin(conn), id, params),
         {:ok, row} <- Mods.get(g.id),
         do: json(conn, Views.moderator(row))
  end

  def decline(conn, %{"id" => id} = params) do
    with :ok <- permit(conn),
         {:ok, n} <- Mods.decline(admin(conn), id, params),
         do: json(conn, Views.nomination(SosBharat.Repo.preload(n, :user)))
  end
end
