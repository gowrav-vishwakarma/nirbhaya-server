defmodule SosBharatWeb.RewardsController do
  use SosBharatWeb, :controller
  alias SosBharat.Rewards

  def leaderboard(conn, params) do
    with {:ok, %{top: top, me: mine}} <- Rewards.leaderboard(me(conn), params) do
      json(conn, %{
        data: Enum.map(top, &Views.leaderboard_row(&1, me(conn).id)),
        me: mine && Views.leaderboard_row(mine, me(conn).id)
      })
    end
  end

  def suggestions(conn, _),
    do: json(conn, %{data: Enum.map(Rewards.list_suggestions(me(conn)), &Views.suggestion/1)})

  def create_suggestion(conn, params) do
    with {:ok, s} <- Rewards.create_suggestion(me(conn), params),
         do: created(conn, Views.suggestion(s))
  end
end
