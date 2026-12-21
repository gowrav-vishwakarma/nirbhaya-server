defmodule SosBharat.AccountsTest do
  use SosBharat.DataCase, async: false
  alias SosBharat.Accounts
  alias SosBharat.Accounts.{OtpChallenge, RefreshToken, User}

  @device %{"device_uid" => "device-1234", "platform" => "android", "app_version" => "3.0.0"}

  defp send_and_capture(phone) do
    parent = self()

    expect(SosBharat.SmsMock, :send_otp, fn p, code ->
      send(parent, {:otp, p, code})
      :ok
    end)

    assert :ok = Accounts.send_otp(phone, "1.2.3.#{:rand.uniform(200)}")
    assert_received {:otp, _, code}
    code
  end

  describe "OTP" do
    test "send + verify creates the user once and returns a session" do
      phone = unique_phone()
      code = send_and_capture(phone)
      assert String.match?(code, ~r/^\d{6}$/)

      assert [%OtpChallenge{code_hash: hash}] =
               Repo.all(from c in OtpChallenge, where: c.phone == ^phone)

      refute hash == code

      assert {:ok, s} =
               Accounts.verify_otp(
                 %{"phone" => phone, "code" => code, "device" => @device},
                 "1.1.1.1"
               )

      assert s.is_new_user
      assert s.user.phone == phone
      assert s.user.sos_id =~ ~r/^[2-9A-HJKMNP-Z]{6}$/
      assert is_binary(s.access_token) and is_binary(s.refresh_token)

      # Code is single use.
      assert {:error, {:unprocessable, "otp_expired", _}} =
               Accounts.verify_otp(
                 %{"phone" => phone, "code" => code, "device" => @device},
                 "1.1.1.1"
               )

      code2 = send_and_capture(phone)

      assert {:ok, s2} =
               Accounts.verify_otp(
                 %{"phone" => phone, "code" => code2, "device" => @device},
                 "1.1.1.1"
               )

      refute s2.is_new_user
      assert s2.user.id == s.user.id
    end

    test "normalises the phone (10 digits → +91)" do
      phone = unique_phone()
      code = send_and_capture(String.replace_prefix(phone, "+91", ""))

      assert {:ok, %{user: %{phone: ^phone}}} =
               Accounts.verify_otp(%{"phone" => phone, "code" => code, "device" => @device}, "ip")
    end

    test "five wrong attempts burn the challenge" do
      phone = unique_phone()
      code = send_and_capture(phone)
      wrong = if code == "000000", do: "111111", else: "000000"

      for _ <- 1..5 do
        assert {:error, {:unprocessable, "otp_invalid", _}} =
                 Accounts.verify_otp(
                   %{"phone" => phone, "code" => wrong, "device" => @device},
                   "ip"
                 )
      end

      assert {:error, {:unprocessable, "otp_expired", _}} =
               Accounts.verify_otp(%{"phone" => phone, "code" => code, "device" => @device}, "ip")
    end

    test "expired codes are refused" do
      phone = unique_phone()
      code = send_and_capture(phone)

      Repo.update_all(from(c in OtpChallenge, where: c.phone == ^phone),
        set: [expires_at: DateTime.add(DateTime.utc_now(), -1)]
      )

      assert {:error, {:unprocessable, "otp_expired", _}} =
               Accounts.verify_otp(%{"phone" => phone, "code" => code, "device" => @device}, "ip")
    end

    test "send is rate limited to 3 per 15 minutes per phone" do
      phone = unique_phone()
      for _ <- 1..3, do: assert(:ok = Accounts.send_otp(phone, "9.9.9.#{:rand.uniform(200)}"))
      assert {:error, {:rate_limited, _}} = Accounts.send_otp(phone, "9.9.9.9")
    end

    test "send is rate limited per IP" do
      ip = "7.7.#{:rand.uniform(250)}.#{:rand.uniform(250)}"
      for _ <- 1..10, do: assert(:ok = Accounts.send_otp(unique_phone(), ip))
      assert {:error, {:rate_limited, _}} = Accounts.send_otp(unique_phone(), ip)
    end

    test "review accounts use the configured code and send no SMS" do
      phone = unique_phone()
      SosBharat.Settings.put("review_accounts", [%{"phone" => phone, "code" => "424242"}])
      expect(SosBharat.SmsMock, :send_otp, 0, fn _, _ -> :ok end)
      assert :ok = Accounts.send_otp(phone, "ip")

      assert {:ok, _} =
               Accounts.verify_otp(
                 %{"phone" => phone, "code" => "424242", "device" => @device},
                 "ip"
               )
    end

    test "SMS failure is reported" do
      expect(SosBharat.SmsMock, :send_otp, fn _, _ -> {:error, :down} end)
      assert {:error, {:sms_failed, :down}} = Accounts.send_otp(unique_phone(), "ip")
    end

    test "invalid phone and missing device are validation errors" do
      assert {:error, {:validation, %{phone: _}}} = Accounts.send_otp("123", "ip")

      assert {:error, {:validation, %{device: _}}} =
               Accounts.verify_otp(%{"phone" => unique_phone(), "code" => "1"}, "ip")
    end

    test "blocked users can't sign in" do
      u = user(status: "blocked")
      code = send_and_capture(u.phone)

      assert {:error, {:forbidden, "account_blocked", _}} =
               Accounts.verify_otp(
                 %{"phone" => u.phone, "code" => code, "device" => @device},
                 "ip"
               )
    end

    test "signing up links pending emergency contacts by phone" do
      owner = user()
      phone = unique_phone()

      c =
        Repo.insert!(%SosBharat.Safety.EmergencyContact{
          user_id: owner.id,
          name: "X",
          phone: phone
        })

      code = send_and_capture(phone)

      {:ok, s} =
        Accounts.verify_otp(%{"phone" => phone, "code" => code, "device" => @device}, "ip")

      assert Repo.reload(c).contact_user_id == s.user.id
    end
  end

  describe "refresh tokens" do
    setup do
      phone = unique_phone()
      code = send_and_capture(phone)

      {:ok, s} =
        Accounts.verify_otp(%{"phone" => phone, "code" => code, "device" => @device}, "ip")

      %{session: s}
    end

    test "rotate, and reuse after the grace window revokes the family", %{session: s} do
      assert {:ok, s2} = Accounts.refresh(s.refresh_token)
      assert s2.refresh_token != s.refresh_token
      # The old token was rotated more than 30 s ago: reuse is theft, whole family revoked.
      age_rotated_tokens(31)
      assert {:error, :unauthorized} = Accounts.refresh(s.refresh_token)
      assert {:error, :unauthorized} = Accounts.refresh(s2.refresh_token)
      assert Repo.aggregate(from(t in RefreshToken, where: is_nil(t.revoked_at)), :count) == 0
    end

    test "a parallel or retried refresh within 30 s gets its own session", %{session: s} do
      assert {:ok, s2} = Accounts.refresh(s.refresh_token)
      # Same old token again right away (a lost response, a second tab): not theft.
      assert {:ok, s3} = Accounts.refresh(s.refresh_token)
      assert s3.refresh_token not in [s.refresh_token, s2.refresh_token]
      # Both new tokens stay usable.
      assert {:ok, _} = Accounts.refresh(s2.refresh_token)
      assert {:ok, _} = Accounts.refresh(s3.refresh_token)
    end

    test "after logout there is no grace", %{session: s} do
      {:ok, %{device_id: did}} = Accounts.Tokens.verify_access(s.access_token)
      :ok = Accounts.logout(s.user.id, did)
      assert {:error, :unauthorized} = Accounts.refresh(s.refresh_token)
    end

    test "tokens are stored hashed", %{session: s} do
      refute Repo.exists?(from t in RefreshToken, where: t.token_hash == ^s.refresh_token)
    end

    test "logout revokes the device's tokens", %{session: s} do
      {:ok, %{device_id: did}} = Accounts.Tokens.verify_access(s.access_token)
      :ok = Accounts.logout(s.user.id, did)
      assert {:error, :unauthorized} = Accounts.refresh(s.refresh_token)
    end

    test "garbage is unauthorized" do
      assert {:error, :unauthorized} = Accounts.refresh("nope")
      assert {:error, :unauthorized} = Accounts.refresh(nil)
    end
  end

  describe "access tokens" do
    test "app tokens are not admin tokens and vice versa" do
      t = Accounts.Tokens.sign_access(1, 2)
      assert {:ok, %{user_id: 1, device_id: 2}} = Accounts.Tokens.verify_access(t)
      assert :error = Accounts.Tokens.verify_admin(t)
      a = Accounts.Tokens.sign_admin(1)
      assert :error = Accounts.Tokens.verify_access(a)
      assert {:ok, 1} = Accounts.Tokens.verify_admin(a)
    end

    test "alg none / tampered tokens are rejected" do
      [h, p, _s] = String.split(Accounts.Tokens.sign_access(1, 2), ".")
      none = Base.url_encode64(~s({"alg":"none","typ":"JWT"}), padding: false)
      assert :error = Accounts.Tokens.verify_access("#{none}.#{p}.")
      assert :error = Accounts.Tokens.verify_access("#{h}.#{p}.AAAA")
    end
  end

  describe "referrals, devices, activity, deletion" do
    test "referral applies once" do
      point_rule("referral_giver", 10, "always")
      point_rule("referral_acceptor", 5, "once")
      referrer = user()
      u = user()
      # Any case and the grouped display form work.
      assert {:ok, u} =
               Accounts.apply_referral(
                 u,
                 String.downcase(SosBharat.Accounts.SosId.format(referrer.sos_id))
               )

      assert u.referred_by_id == referrer.id
      assert Repo.reload(referrer).points == 10
      assert Repo.reload(u).points == 5

      assert {:error, {:unprocessable, "referral_already_set", _}} =
               Accounts.apply_referral(u, referrer.sos_id)

      assert {:error, {:validation, _}} = Accounts.apply_referral(user(), "zzzz")
      me = user()
      assert {:error, {:validation, _}} = Accounts.apply_referral(me, me.sos_id)
    end

    test "a push token belongs to one account" do
      a = user()
      b = user()

      {:ok, da} =
        Accounts.upsert_device(a, %{
          "device_uid" => "uid-a-1",
          "platform" => "android",
          "push_token" => "tok"
        })

      {:ok, _} =
        Accounts.upsert_device(b, %{
          "device_uid" => "uid-b-1",
          "platform" => "android",
          "push_token" => "tok"
        })

      assert Repo.reload(da).push_token == nil
    end

    test "activity counts once per IST day" do
      point_rule("app_open", 1, "daily")
      u = user()
      assert {:ok, %{counted: true}} = Accounts.record_activity(u)
      assert {:ok, %{counted: false}} = Accounts.record_activity(u)
      assert Repo.reload(u).points == 1
    end

    test "deletion request, cancel and purge" do
      u = user()
      {:ok, u} = Accounts.request_deletion(u, "bye")
      assert u.status == "delete_requested"
      {:ok, u} = Accounts.cancel_deletion(u)
      assert u.status == "active"
      {:ok, u} = Accounts.request_deletion(u, "bye")
      sos_event(u)
      place(u)
      assert {:ok, 0} = Accounts.purge_deleted_users()

      assert {:ok, 1} =
               Accounts.purge_deleted_users(DateTime.add(DateTime.utc_now(), 31 * 86_400))

      refute Repo.get(User, u.id)

      assert Repo.aggregate(
               from(e in SosBharat.Safety.SosEvent, where: e.user_id == ^u.id),
               :count
             ) == 0
    end
  end

  defp age_rotated_tokens(seconds) do
    from(t in RefreshToken, where: not is_nil(t.revoked_at))
    |> Repo.update_all(set: [revoked_at: DateTime.add(DateTime.utc_now(), -seconds)])
  end
end
