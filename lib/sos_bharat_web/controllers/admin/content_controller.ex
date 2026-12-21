defmodule SosBharatWeb.Admin.ContentController do
  @moduledoc "Admin: news, point rules, leaderboard, admins and roles."
  use SosBharatWeb, :controller
  alias SosBharat.{Admin, AuditLog, News, Repo, Rewards}
  alias SosBharat.Admin.{AdminUser, Role}
  alias SosBharat.Rewards.PointRule

  defp permit(conn, perm), do: Policy.authorize(:admin, admin(conn), perm)

  defp audit(conn, action, target, meta \\ %{}),
    do: AuditLog.record({:admin, admin(conn).id}, action, target, meta, ip(conn))

  # ---------------------------------------------------------------- news
  def news_index(conn, params) do
    with :ok <- permit(conn, "news.read"),
         {:ok, rows, next} <- News.list(params, admin: true) do
      json(
        conn,
        Views.page(Repo.preload(rows, :translations, force: true), next, &Views.news_admin/1)
      )
    end
  end

  def news_show(conn, %{"id" => id}) do
    with :ok <- permit(conn, "news.read"),
         {:ok, a} <- News.get(id, nil, admin: true),
         do: json(conn, Views.news_admin(Repo.preload(a, :translations, force: true)))
  end

  def news_create(conn, params) do
    with :ok <- permit(conn, "news.write"),
         {:ok, a} <- News.create(params) do
      audit(conn, "news.created", {:news, a.id})
      created(conn, Views.news_admin(Repo.preload(a, :translations)))
    end
  end

  def news_update(conn, %{"id" => id} = params) do
    with :ok <- permit(conn, "news.write"),
         {:ok, a} <- News.get(id, nil, admin: true),
         {:ok, a} <- News.update(a, params) do
      audit(conn, "news.updated", {:news, a.id})
      json(conn, Views.news_admin(Repo.preload(a, :translations, force: true)))
    end
  end

  def news_delete(conn, %{"id" => id}) do
    with :ok <- permit(conn, "news.write"),
         {:ok, a} <- News.get(id, nil, admin: true),
         {:ok, _} <- News.delete(a) do
      audit(conn, "news.deleted", {:news, a.id})
      no_content(conn)
    end
  end

  def translation_put(conn, %{"id" => id, "lang" => lang} = params) do
    with :ok <- permit(conn, "news.write"),
         {:ok, a} <- News.get(id, nil, admin: true),
         {:ok, t} <- News.put_translation(a, lang, params) do
      audit(conn, "news.translation_saved", {:news, a.id}, %{lang: lang})
      json(conn, %{language: t.language, title: t.title, body: t.body})
    end
  end

  def translation_delete(conn, %{"id" => id, "lang" => lang}) do
    with :ok <- permit(conn, "news.write"),
         {:ok, a} <- News.get(id, nil, admin: true) do
      News.delete_translation(a, lang)
      audit(conn, "news.translation_deleted", {:news, a.id}, %{lang: lang})
      no_content(conn)
    end
  end

  def news_fetch(conn, _) do
    with :ok <- permit(conn, "news.write") do
      Oban.insert_all([
        SosBharat.News.Workers.FetchNews.new(%{"kind" => "rss"}),
        SosBharat.News.Workers.FetchNews.new(%{"kind" => "mediastack"})
      ])

      audit(conn, "news.fetch_requested", nil)
      conn |> put_status(202) |> json(%{status: "queued"})
    end
  end

  def news_sources(conn, _) do
    with :ok <- permit(conn, "news.write"), do: json(conn, News.sources())
  end

  def put_news_sources(conn, params) do
    value = Map.take(params, ["rss", "mediastack"])

    valid? =
      is_list(value["rss"] || []) and
        Enum.all?(
          value["rss"] || [],
          &(is_map(&1) and is_binary(&1["url"]) and String.match?(&1["url"], ~r{^https?://}))
        ) and
        is_map(value["mediastack"] || %{})

    with :ok <- permit(conn, "news.write"),
         true <-
           valid? ||
             {:error, {:validation, %{rss: ["must be a list of {url, categories, is_indian}"]}}},
         {:ok, _} <- News.put_sources(value) do
      audit(conn, "news.sources_updated", nil)
      json(conn, News.sources())
    end
  end

  # ---------------------------------------------------------------- point rules & leaderboard
  def rules(conn, _) do
    with :ok <- permit(conn, "rewards.write"),
         do: json(conn, %{data: Enum.map(Rewards.list_rules(), &Views.point_rule/1)})
  end

  def rule_create(conn, params) do
    with :ok <- permit(conn, "rewards.write"),
         {:ok, r} <- Rewards.upsert_rule(%PointRule{}, params) do
      audit(
        conn,
        "rewards.rule_created",
        {:point_rule, r.id},
        Map.take(params, ~w(action points frequency))
      )

      created(conn, Views.point_rule(r))
    end
  end

  def rule_update(conn, %{"id" => id} = params) do
    with :ok <- permit(conn, "rewards.write"),
         %PointRule{} = r <- Rewards.get_rule(int_id(id)),
         {:ok, r} <- Rewards.upsert_rule(r, Map.drop(params, ["id", "action"])) do
      audit(
        conn,
        "rewards.rule_updated",
        {:point_rule, r.id},
        Map.take(params, ~w(points frequency active))
      )

      json(conn, Views.point_rule(r))
    end
  end

  def rule_delete(conn, %{"id" => id}) do
    with :ok <- permit(conn, "rewards.write"),
         %PointRule{} = r <- Rewards.get_rule(int_id(id)) do
      Repo.delete!(r)
      SosBharat.Cache.clear()
      audit(conn, "rewards.rule_deleted", {:point_rule, r.id})
      no_content(conn)
    end
  end

  def leaderboard(conn, params) do
    viewer = %SosBharat.Accounts.User{id: 0, city: params["city"], state: params["state"]}

    with :ok <- permit(conn, "rewards.read"),
         {:ok, %{top: top}} <- Rewards.leaderboard(viewer, params),
         do: json(conn, %{data: Enum.map(top, &Views.leaderboard_row(&1, 0))})
  end

  # ---------------------------------------------------------------- admins & roles
  def admins(conn, _) do
    with :ok <- permit(conn, "admins.manage"),
         do: json(conn, %{data: Enum.map(Admin.list_admins(), &Views.admin/1)})
  end

  def admin_create(conn, params) do
    with :ok <- permit(conn, "admins.manage"),
         {:ok, a, link} <- Admin.create_admin(admin(conn), params),
         do: created(conn, %{admin: Views.admin(a), setup_link: link})
  end

  def admin_update(conn, %{"id" => id} = params) do
    with :ok <- permit(conn, "admins.manage"),
         %AdminUser{} = a <- Admin.get_admin(int_id(id)),
         {:ok, a} <- Admin.update_admin(admin(conn), a, Map.drop(params, ["id"])),
         do: json(conn, Views.admin(a))
  end

  def admin_delete(conn, %{"id" => id}) do
    with :ok <- permit(conn, "admins.manage"),
         %AdminUser{} = a <- Admin.get_admin(int_id(id)),
         :ok <- Admin.delete_admin(admin(conn), a),
         do: no_content(conn)
  end

  def roles(conn, _) do
    with :ok <- permit(conn, "admins.manage"),
         do: json(conn, %{data: Enum.map(Admin.list_roles(), &Views.role/1)})
  end

  def role_create(conn, params) do
    with :ok <- permit(conn, "admins.manage"),
         {:ok, r} <- Admin.save_role(admin(conn), %Role{}, params),
         do: created(conn, Views.role(r))
  end

  def role_update(conn, %{"id" => id} = params) do
    with :ok <- permit(conn, "admins.manage"),
         %Role{} = r <- Admin.get_role(int_id(id)),
         {:ok, r} <- Admin.save_role(admin(conn), r, Map.drop(params, ["id"])),
         do: json(conn, Views.role(r))
  end

  def role_delete(conn, %{"id" => id}) do
    with :ok <- permit(conn, "admins.manage"),
         %Role{} = r <- Admin.get_role(int_id(id)),
         :ok <- Admin.delete_role(admin(conn), r),
         do: no_content(conn)
  end

  def permissions(conn, _) do
    with :ok <- permit(conn, "admins.manage"), do: json(conn, %{data: Admin.permissions()})
  end
end
