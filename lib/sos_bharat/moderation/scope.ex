defmodule SosBharat.Moderation.Scope do
  @moduledoc """
  What a scoped admin may see in the console (docs/moderation.md §1). Global admins see everything;
  `area` admins only rows whose `district_code` is one of their district grants or whose `state`
  is one of their state grants. Plain equality on profile data, no location search.
  (Community moderators never use the console: their checks live in the app API, phase 3.)

  | Resource | district_code / state |
  |---|---|
  | users | their profile |
  | posts (and reports) | the author's when posted |
  | SOS events | the person's when raised |
  | shops | the owner's profile |
  | orders | their shop's |
  """
  import Ecto.Query

  alias SosBharat.Accounts.User
  alias SosBharat.Admin.AdminUser
  alias SosBharat.Commerce.{Order, Shop}
  alias SosBharat.Community.{Post, PostReport}
  alias SosBharat.Moderation.Grant
  alias SosBharat.Repo
  alias SosBharat.Safety.SosEvent

  def global?(%AdminUser{scope: "area"}), do: false
  def global?(_), do: true

  @doc "`:all`, or `{district_codes, states}` from the admin's active grants."
  def ranges(%AdminUser{scope: "area", id: id}) do
    grants =
      Repo.all(
        from g in Grant,
          where: g.admin_id == ^id and g.status == "active",
          select: {g.level, g.district_code, g.state}
      )

    if Enum.any?(grants, &(elem(&1, 0) == "national")),
      do: :all,
      else:
        {for({"district", code, _} <- grants, do: code),
         for({"state", _, state} <- grants, do: state)}
  end

  def ranges(_), do: :all

  @doc "Limits a query on `resource` to the admin's ranges (no-op for global admins and nil)."
  def apply(q, resource, admin) do
    case ranges(admin) do
      :all -> q
      {codes, states} -> limit(q, resource, codes, states)
    end
  end

  defp limit(q, resource, codes, states) when resource in [:posts, :sos, :users],
    do: where(q, [x], x.district_code in ^codes or x.state in ^states)

  defp limit(q, :reports, codes, states) do
    posts = limit(from(p in Post, select: p.id), :posts, codes, states)
    where(q, [r], r.post_id in subquery(posts))
  end

  defp limit(q, :shops, codes, states) do
    owners = limit(from(u in User, select: u.id), :users, codes, states)
    where(q, [s], s.user_id in subquery(owners))
  end

  defp limit(q, :orders, codes, states) do
    shops = limit(from(s in Shop, select: s.id), :shops, codes, states)
    where(q, [o], o.shop_id in subquery(shops))
  end

  @doc "Whether the row with `id` is inside the admin's ranges (always true for global admins)."
  def visible?(admin, resource, id) do
    global?(admin) or
      resource
      |> base()
      |> where([x], x.id == ^id)
      |> __MODULE__.apply(resource, admin)
      |> Repo.exists?()
  end

  defp base(:posts), do: Post
  defp base(:reports), do: PostReport
  defp base(:sos), do: SosEvent
  defp base(:users), do: User
  defp base(:shops), do: Shop
  defp base(:orders), do: Order

  @doc """
  For raw SQL (stats): `[all?, district_codes, states]`, used as
  `($n OR x.district_code = ANY($n+1) OR x.state = ANY($n+2))`.
  """
  def sql_params(admin) do
    case ranges(admin) do
      :all -> [true, [], []]
      {codes, states} -> [false, codes, states]
    end
  end
end
