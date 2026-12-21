defmodule SosBharat.Neighbourhood do
  @moduledoc """
  "My neighbourhood" (docs/product-plan.md, pillar 1): a geohash-6 cell plus its 8 neighbours.
  Home cell = the cell of the user's first volunteer place.

  The home screen (§9.3) shows the stats plus `sections`: the latest 3 active posts of each
  enabled typed kind (help, job, offer, classified, request) and the 3 newest shops, all from the
  9 cells. This in-app view replaces a daily digest push (no push cost).
  """
  import Ecto.Query

  alias SosBharat.{Clock, Repo}
  alias SosBharat.Accounts.User
  alias SosBharat.Geo.Cell

  @doc "Neighbourhood of `lat`/`lng` params, else of the home cell. `{:ok, map}` or an error."
  def for_user(%User{} = user, params) do
    case SosBharat.Geo.parse(params) do
      {:ok, %Geo.Point{coordinates: {lng, lat}}} -> {:ok, home_view(Cell.of(lat, lng), user)}
      :error -> {:error, {:validation, %{lat: ["lat/lng are invalid"]}}}
      :none -> home(user)
    end
  end

  defp home(user) do
    case SosBharat.Safety.home_cell(user.id) do
      nil ->
        {:error,
         {:unprocessable, "home_place_required",
          "Add a volunteer place (your home) first, or send lat/lng."}}

      cell ->
        {:ok, home_view(cell, user)}
    end
  end

  defp home_view(cell, user) do
    s = summary(cell)
    Map.put(s, :sections, sections(s.cells, user))
  end

  @per_section 3
  @section_days 30

  @doc "Latest posts per typed kind (`%{kind => [Post]}`) and `shops_new`, in `cells`."
  def sections(cells, %User{} = viewer, now \\ Clock.now()) do
    kinds =
      SosBharat.Community.Kinds.enabled_typed()
      |> then(&if SosBharat.Community.minor?(viewer), do: &1 -- ["job"], else: &1)

    posts =
      cells
      |> section_query(kinds, now)
      |> Repo.all()
      |> Repo.preload(:user)
      |> Enum.group_by(& &1.kind)

    shops =
      Repo.all(
        from s in SosBharat.Commerce.Shop,
          where: s.cell in ^cells and s.status == "active",
          order_by: [desc: s.inserted_at],
          limit: @per_section
      )

    kinds
    |> Map.new(&{&1, Map.get(posts, &1, [])})
    |> Map.put("shops_new", shops)
  end

  @doc false
  def section_query(cells, kinds, now) do
    ranked =
      from p in SosBharat.Community.Post,
        where:
          p.cell in ^cells and p.status == "active" and p.kind in ^kinds and
            p.inserted_at > ^DateTime.add(now, -@section_days * 86_400) and
            (is_nil(p.expires_at) or p.expires_at > ^now),
        select: %{
          id: p.id,
          rn:
            over(row_number(), partition_by: p.kind, order_by: [desc: p.inserted_at, desc: p.id])
        }

    from p in SosBharat.Community.Post,
      join: r in subquery(ranked),
      on: r.id == p.id,
      where: r.rn <= @per_section,
      order_by: [desc: p.inserted_at, desc: p.id]
  end

  @doc "`%{cell, cells, stats: %{volunteers_active_7d, shops, posts_7d}}`."
  def summary(cell) do
    cells = Cell.neighbourhood(cell)
    since = DateTime.add(Clock.now(), -7 * 86_400)
    %{volunteers: v, shops: s, posts: p} = stat_queries(cells, since)

    %{
      cell: cell,
      cells: cells,
      stats: %{volunteers_active_7d: Repo.one(v), shops: Repo.one(s), posts_7d: Repo.one(p)}
    }
  end

  @doc false
  def stat_queries(cells, since) do
    %{
      volunteers:
        from(p in SosBharat.Safety.Place,
          join: u in User,
          on: u.id == p.user_id,
          where:
            p.kind == "volunteer" and p.cell in ^cells and u.is_volunteer and u.status == "active" and
              u.last_seen_at > ^since,
          select: count(p.user_id, :distinct)
        ),
      shops:
        from(s in SosBharat.Commerce.Shop,
          where: s.cell in ^cells and s.status == "active",
          select: count(s.id)
        ),
      posts:
        from(p in SosBharat.Community.Post,
          where: p.cell in ^cells and p.status == "active" and p.inserted_at > ^since,
          select: count(p.id)
        )
    }
  end
end
