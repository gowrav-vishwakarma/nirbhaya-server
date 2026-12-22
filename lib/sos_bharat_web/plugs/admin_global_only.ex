defmodule SosBharatWeb.Plugs.AdminGlobalOnly do
  @moduledoc """
  Console sections only global admins may use, whatever their role allows (docs/moderation.md,
  api.md §2.12a): a district/state-scoped admin gets 403 here. Runs after AdminAuth.
  """
  @behaviour Plug
  alias SosBharat.Moderation.Scope
  alias SosBharatWeb.Problem

  @global_only ~r{^/api/v1/admin/(news|config|storage|roles|permissions|admins|point-rules|search-synonyms|post-categories|banned-phrases|leaderboard|care|suggestions|moderators|moderator-nominations|moderation-actions)(/|$)}

  def global_only?(path), do: Regex.match?(@global_only, path)

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{assigns: %{current_admin: admin}} = conn, _opts) do
    if not Scope.global?(admin) and global_only?(conn.request_path),
      do: Problem.send(conn, 403, "global_only", "Only global admins can use this."),
      else: conn
  end

  def call(conn, _opts), do: conn
end
