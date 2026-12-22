defmodule SosBharat.E2E do
  @moduledoc """
  Deterministic fixtures for the e2e stack (`bin/e2e`, `mix sos.seed_e2e`). Builds on the dev
  seeds (priv/repo/seeds.exs: users ASHA22/RAVI22/MEERA2/ARJUN2/KAVITA with phones
  +919999900001..5, three shops) and adds: one post per kind, a trusted contact (§8), one
  active SOS, and admins with known passwords (one with a known TOTP secret).

  Refuses to run when APP_ENV is production. The values are documented in the README.
  """
  import Ecto.Query
  alias SosBharat.{Community, Repo, Settings}
  alias SosBharat.Accounts.User
  alias SosBharat.Admin.{AdminUser, Role}
  alias SosBharat.Safety.{EmergencyContact, Sos, SosEvent}

  @admin_password "E2e-Admin-Pass-2026"
  @totp_secret_b32 "JBSWY3DPEHPK3PXP"

  def admin_password, do: @admin_password
  def totp_secret, do: @totp_secret_b32

  @doc "For releases: `bin/sos_bharat eval 'SosBharat.E2E.release_seed()'`."
  def release_seed do
    SosBharat.Release.migrate()
    Application.ensure_all_started(:sos_bharat)
    seed()
  end

  # sobelow_skip ["RCE.CodeModule"]
  def seed do
    if Settings.public(:environment) == "production",
      do: raise("SosBharat.E2E.seed refuses to run when APP_ENV=production")

    Application.put_env(:sos_bharat, :demo_seeds, true)
    System.put_env("DEV_ADMIN_PASSWORD", @admin_password)
    Code.eval_file(Path.join(:code.priv_dir(:sos_bharat), "repo/seeds.exs"))

    Settings.put("features.post_kinds", ~w(job help classified offer request event))
    users = users()
    trust(users)
    posts(users)
    sos(users)
    admins()
    summary()
  end

  defp users do
    for code <- ~w(ASHA22 RAVI22 MEERA2 ARJUN2 KAVITA), into: %{} do
      {code, Repo.get_by!(User, sos_id: code)}
    end
  end

  # Ravi (RAVI22) may raise an SOS for Asha and sees her last location.
  defp trust(u) do
    from(c in EmergencyContact,
      where: c.user_id == ^u["ASHA22"].id and c.contact_user_id == ^u["RAVI22"].id
    )
    |> Repo.update_all(set: [can_raise_sos: true, share_last_location: true])
  end

  defp posts(u) do
    kirana = Repo.get_by!(SosBharat.Commerce.Shop, user_id: u["ARJUN2"].id)
    valid_until = DateTime.utc_now() |> DateTime.add(20 * 86_400) |> DateTime.to_iso8601()

    specs = [
      {"ARJUN2", "job", "E2E: Shop helper needed",
       %{
         "category" => "shop_assistant",
         "type" => "part_time",
         "pay_period" => "month",
         "pay_amount_paise" => 1_200_000
       }},
      {"ASHA22", "help", "E2E: Need O+ blood at SMS hospital",
       %{"category" => "blood", "urgency" => "high", "blood_group" => "O+"}},
      {"RAVI22", "classified", "E2E: Bicycle for sale",
       %{"mode" => "sell", "price_paise" => 250_000}},
      {"ARJUN2", "offer", "E2E: 10% off on atta",
       %{"valid_until" => valid_until, "shop_id" => kirana.id}},
      {"MEERA2", "request", "E2E: Looking for a tailor",
       %{"wanted_text" => "Tailor for blouse stitching"}},
      {"KAVITA", "post", "E2E: Street light fixed", nil}
    ]

    for {code, kind, title, details} <- specs,
        not Repo.exists?(from p in Community.Post, where: p.title == ^title) do
      params = %{
        "kind" => kind,
        "title" => title,
        "body" => "Fixture post for e2e tests.",
        "lat" => 26.9124,
        "lng" => 75.7873,
        "show_location" => true,
        "details" => details
      }

      {:ok, _} = Community.create_post(u[code], params)
    end
  end

  # Kavita has an active SOS (no countdown) that her contacts were alerted to.
  defp sos(u) do
    kavita = u["KAVITA"]

    unless Repo.exists?(
             from e in SosEvent, where: e.user_id == ^kavita.id and e.status == "active"
           ) do
      {:ok, e, _} =
        Sos.create(
          kavita,
          %{
            "lat" => 26.94,
            "lng" => 75.81,
            "countdown_s" => 0,
            "trigger_source" => "app_button",
            "threat" => "medical"
          },
          "e2e-kavita-sos-0001"
        )

      Sos.alert_contacts(e.id)
    end
  end

  defp admins do
    super_role = Repo.get_by!(Role, name: "super_admin")

    unless Repo.get_by(AdminUser, email: "totp@sosbharat.local") do
      %AdminUser{role_id: super_role.id}
      |> AdminUser.changeset(%{email: "totp@sosbharat.local", name: "TOTP Admin"})
      |> AdminUser.password_changeset(%{"password" => @admin_password})
      |> Ecto.Changeset.change(
        totp_enabled: true,
        totp_secret_enc: SosBharat.Admin.encrypt_totp_secret(Base.decode32!(@totp_secret_b32))
      )
      |> Repo.insert!()
    end
  end

  defp summary do
    IO.puts("""

      E2E fixtures ready.
      Users (OTP via GET /api/v1/dev/otp/<phone>): +919999900001 ASHA22 · +919999900002 RAVI22 ·
        +919999900003 MEERA2 · +919999900004 ARJUN2 (shop owner) · +919999900005 KAVITA (active SOS)
      Admins: admin@sosbharat.local / #{@admin_password}
              totp@sosbharat.local / #{@admin_password} (TOTP secret #{@totp_secret_b32})
    """)
  end
end
