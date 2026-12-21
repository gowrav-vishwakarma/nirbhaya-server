defmodule SosBharat.Factory do
  @moduledoc "Test data builders."
  alias SosBharat.Repo
  alias SosBharat.Accounts.{Device, Tokens, User}
  alias SosBharat.Admin.{AdminUser, Role, RolePermission}
  alias SosBharat.Safety.{EmergencyContact, Place, SosEvent}

  # Jaipur city centre.
  @lat 26.9124
  @lng 75.7873
  def base_lat, do: @lat
  def base_lng, do: @lng

  def unique_phone do
    n = System.unique_integer([:positive]) |> rem(100_000_000)
    "+9198" <> String.pad_leading(Integer.to_string(n), 8, "0")
  end

  def user(attrs \\ %{}) do
    attrs = Map.new(attrs)

    user =
      %User{
        phone: unique_phone(),
        name: "Test User",
        age_group: "woman_18_35",
        city: "Jaipur",
        state: "Rajasthan"
      }
      |> struct(attrs)
      |> with_district()
      |> Repo.insert!()

    user
    |> Ecto.Changeset.change(sos_id: user.sos_id || SosBharat.Accounts.SosId.generate())
    |> Repo.update!()
  end

  # As the profile does: the LGD code of a (state, city) pair that is a district.
  defp with_district(%User{district_code: nil} = u) do
    case SosBharat.Geo.Districts.lookup(u.state, u.city) do
      %{code: code} -> %{u | district_code: code}
      nil -> u
    end
  end

  defp with_district(u), do: u

  def device(%User{} = user, attrs \\ %{}) do
    %Device{
      user_id: user.id,
      device_uid: "dev-#{System.unique_integer([:positive])}",
      platform: "android"
    }
    |> struct(attrs)
    |> Repo.insert!()
  end

  @doc "Access token for a new device of `user`."
  def token(%User{} = user) do
    d = device(user)
    Tokens.sign_access(user.id, d.id)
  end

  def contact(%User{} = owner, %User{} = contact_user, attrs \\ %{}) do
    %EmergencyContact{
      user_id: owner.id,
      contact_user_id: contact_user.id,
      name: contact_user.name || "C",
      phone: contact_user.phone,
      status: "accepted"
    }
    |> struct(attrs)
    |> Repo.insert!()
  end

  @doc "A volunteer place `dlat`/`dlng` degrees from Jaipur centre (0.001° lat ≈ 111 m)."
  def place(%User{} = user, dlat \\ 0.0, dlng \\ 0.0, attrs \\ %{}) do
    %Place{
      user_id: user.id,
      name: "Place #{System.unique_integer([:positive])}",
      kind: "volunteer",
      geo: SosBharat.Geo.point(@lat + dlat, @lng + dlng)
    }
    |> struct(attrs)
    |> Repo.insert!()
  end

  @doc "An active shop owned by `user`, `dlat`/`dlng` degrees from Jaipur centre."
  def shop(%User{} = user, dlat \\ 0.0, dlng \\ 0.0, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    %SosBharat.Commerce.Shop{
      user_id: user.id,
      name: "Shop #{n}",
      slug: "shop-#{n}",
      category: "grocery",
      accepting_orders: true,
      geo: SosBharat.Geo.point(@lat + dlat, @lng + dlng)
    }
    |> struct(attrs)
    |> Repo.insert!()
  end

  def item(%SosBharat.Commerce.Shop{} = shop, title, attrs \\ %{}) do
    %SosBharat.Commerce.CatalogItem{shop_id: shop.id, title: title, price_paise: 5000}
    |> struct(attrs)
    |> Repo.insert!()
  end

  @doc "A post inserted directly (no daily limits), `dlat` degrees north of Jaipur centre."
  def post_row(%User{} = user, dlat \\ 0.0, attrs \\ %{}) do
    %SosBharat.Community.Post{
      user_id: user.id,
      kind: "post",
      title: "Post #{System.unique_integer([:positive])}",
      body: "Hello",
      geo: SosBharat.Geo.point(@lat + dlat, @lng),
      state: user.state,
      city: user.city,
      district_code: user.district_code
    }
    |> struct(attrs)
    |> Repo.insert!()
  end

  def sos_event(%User{} = user, attrs \\ %{}) do
    e =
      %SosEvent{
        user_id: user.id,
        status: "active",
        geo: SosBharat.Geo.point(@lat, @lng),
        escalation_level: 1,
        alert_at: DateTime.utc_now()
      }
      |> struct(attrs)
      |> Repo.insert!()

    e |> Ecto.Changeset.change(media_room: "sos-#{e.id}") |> Repo.update!()
  end

  def admin(permissions \\ :super) do
    role =
      case permissions do
        :super ->
          Repo.get_by(Role, name: "super_admin") || Repo.insert!(%Role{name: "super_admin"})

        perms ->
          r = Repo.insert!(%Role{name: "r#{System.unique_integer([:positive])}"})
          Enum.each(perms, &Repo.insert!(%RolePermission{role_id: r.id, permission: &1}))
          r
      end

    %AdminUser{role_id: role.id}
    |> AdminUser.changeset(%{
      email: "admin#{System.unique_integer([:positive])}@test.local",
      name: "Admin"
    })
    |> AdminUser.password_changeset(%{"password" => "correct horse battery"})
    |> Repo.insert!()
    |> Repo.preload(:role)
  end

  def admin_token(%AdminUser{id: id}), do: Tokens.sign_admin(id)

  def point_rule(action, points, frequency) do
    Repo.insert!(
      %SosBharat.Rewards.PointRule{action: action, points: points, frequency: frequency},
      on_conflict: {:replace, [:points, :frequency]},
      conflict_target: :action
    )
  end
end
