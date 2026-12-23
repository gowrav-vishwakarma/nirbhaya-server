defmodule SosBharat.IntegrationsTest do
  use SosBharat.DataCase, async: false

  alias SosBharat.Media.LiveKit
  alias SosBharat.Media.Storage.{Local, S3}
  alias SosBharat.News.Sources.Rss
  alias SosBharat.Notifications.Push.Fcm
  alias SosBharat.Notifications.Workers.PushWorker

  describe "FCM" do
    test "SOS messages use the sosalert sound, the SOS channel and high priority" do
      m =
        Fcm.build("tok", %{
          title: "SOS",
          body: "help",
          data: %{sos_event_id: 5, type: "sos_alert"},
          sos: :siren
        })

      assert m.android.priority == "HIGH"
      assert m.android.notification.sound == "sosalert"
      assert m.android.notification.channel_id == "sos_siren"
      assert m.apns.headers["apns-priority"] == "10"
      assert m.apns.payload.aps.sound == "sosalert.caf"
      assert m.data["alarm"] == "siren"
      assert m.data["sos_event_id"] == "5"

      # The person in danger: at once, but nothing anyone can hear.
      quiet = Fcm.build("tok", %{title: "t", body: "b", data: %{}, sos: :quiet})
      assert quiet.android.priority == "HIGH"
      assert quiet.android.notification.channel_id == "sos_quiet"
      refute Map.has_key?(quiet.android.notification, :sound)
      refute Map.has_key?(quiet.apns.payload.aps, :sound)
      assert quiet.data["alarm"] == "quiet"

      normal = Fcm.build("tok", %{title: "t", body: "b", data: %{}, sos: nil})
      assert normal.android.priority == "NORMAL"

      orders =
        Fcm.build("tok", %{title: "t", body: "b", data: %{}, sos: nil, channel: "orders"})

      assert orders.android.priority == "HIGH"
      assert orders.android.notification == %{channel_id: "orders", sound: "default"}
    end
  end

  describe "push worker" do
    test "invalid tokens are removed, others kept" do
      u = user()
      bad = device(u, push_token: "bad-token")
      good = device(u, push_token: "good-token")

      expect(SosBharat.PushMock, :send, 2, fn
        "bad-token", _ -> {:error, :invalid_token}
        "good-token", _ -> :ok
      end)

      assert :ok =
               perform_job(PushWorker, %{
                 "user_id" => u.id,
                 "title" => "t",
                 "body" => "b",
                 "sos" => "siren"
               })

      assert Repo.reload(bad).push_token == nil
      assert Repo.reload(good).push_token == "good-token"
    end

    test "retries when every device fails transiently" do
      u = user()
      device(u, push_token: "t")
      expect(SosBharat.PushMock, :send, fn _, _ -> {:error, :timeout} end)

      assert {:error, _} =
               perform_job(PushWorker, %{"user_id" => u.id, "title" => "t", "body" => "b"})
    end
  end

  describe "LiveKit" do
    test "tokens are room scoped and signed with the API secret" do
      t = LiveKit.participant_token("sos-1", "user-1", "A", :publisher)
      cfg = LiveKit.config()
      signer = Joken.Signer.create("HS256", cfg[:api_secret])
      assert {:ok, claims} = Joken.verify(t, signer)
      assert claims["iss"] == cfg[:api_key]
      assert claims["sub"] == "user-1"
      assert claims["video"]["room"] == "sos-1"
      assert claims["video"]["roomJoin"] == true
      refute claims["video"]["roomAdmin"]
      observer = LiveKit.participant_token("sos-1", "admin-1", "Ops", :observer)
      {:ok, oc} = Joken.verify(observer, signer)
      assert oc["video"]["canPublish"] == false
    end
  end

  describe "storage" do
    test "local signatures bind key, type and size; path traversal refused" do
      {:ok, %{url: url}} = Local.presign_put("post/1/a.jpg", "image/jpeg", 100)
      q = url |> URI.parse() |> Map.get(:query) |> URI.decode_query()

      assert {:ok, 100} =
               Local.verify("post/1/a.jpg", "image/jpeg", q["size"], q["exp"], q["sig"])

      assert :error = Local.verify("post/1/b.jpg", "image/jpeg", q["size"], q["exp"], q["sig"])
      assert :error = Local.verify("post/1/a.jpg", "text/html", q["size"], q["exp"], q["sig"])
      assert :error = Local.verify("post/1/a.jpg", "image/jpeg", "101", q["exp"], q["sig"])
      assert :error = Local.path("../../etc/passwd")
      assert {:ok, _} = Local.path("post/1/a.jpg")
    end

    test "S3 presigned PUT signs content-type and content-length" do
      Application.put_env(:sos_bharat, S3,
        endpoint: "https://s3.example.com",
        region: "ap-south-1",
        bucket: "b",
        access_key: "AKIDEXAMPLE",
        secret_key: "secret"
      )

      {:ok, p} = S3.presign_put("post/1/a.jpg", "image/jpeg", 100)
      assert p.url =~ "https://s3.example.com/b/post/1/a.jpg?"
      assert p.url =~ "X-Amz-Signature="
      assert p.url =~ "content-length%3Bcontent-type" or p.url =~ "content-length;content-type"
      assert p.headers["content-length"] == "100"
    end
  end

  describe "RSS" do
    @feed """
    <?xml version="1.0"?>
    <rss version="2.0"><channel>
      <item><title>Women helpline 181 launched</title><link>https://n.example/1</link>
        <description>&lt;p&gt;New &lt;b&gt;helpline&lt;/b&gt;&lt;/p&gt;</description>
        <pubDate>Mon, 21 Dec 2026 10:00:00 +0530</pubDate>
        <enclosure url="https://img.example/1.jpg" type="image/jpeg"/></item>
      <item><title></title><link>https://n.example/2</link></item>
    </channel></rss>
    """

    test "parses items and strips HTML" do
      [item] = Rss.parse(@feed, %{"categories" => ["safety"]})
      assert item.title == "Women helpline 181 launched"
      assert item.body == "New helpline"
      assert item.image_url == "https://img.example/1.jpg"
      assert item.categories == ["safety"]
      assert DateTime.to_iso8601(item.published_at) == "2026-12-21T04:30:00Z"
    end

    test "entity expansion (billion laughs / XXE) is refused" do
      evil = """
      <?xml version="1.0"?>
      <!DOCTYPE r [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">]>
      <rss><channel><item><title>&b;</title><link>x</link></item></channel></rss>
      """

      assert Rss.parse(evil, %{}) == []
      assert Rss.parse("not xml", %{}) == []
    end

    test "store dedupes by title (case-insensitive)" do
      items = [
        %{title: "Same", source_url: "https://a/1"},
        %{title: "same", source_url: "https://a/2"}
      ]

      assert SosBharat.News.store(items, "rss") == 1
      assert SosBharat.News.store(items, "rss") == 0
    end

    test "fetch runs configured sources" do
      expect(SosBharat.NewsSourceMock, :fetch, fn _ ->
        {:ok, [%{title: "From mock", source_url: "https://m/1"}]}
      end)

      assert {:ok, 1} = SosBharat.News.fetch()
    end
  end

  describe "rewards" do
    test "frequency caps: once, daily, always per ref" do
      u = user()
      point_rule("r_once", 5, "once")
      point_rule("r_daily", 2, "daily")
      point_rule("r_always", 1, "always")
      assert SosBharat.Rewards.award(u.id, "r_once") == 5
      assert SosBharat.Rewards.award(u.id, "r_once") == 0
      assert SosBharat.Rewards.award(u.id, "r_daily") == 2
      assert SosBharat.Rewards.award(u.id, "r_daily") == 0
      assert SosBharat.Rewards.award(u.id, "r_always", {"post", 1}) == 1
      assert SosBharat.Rewards.award(u.id, "r_always", {"post", 1}) == 0
      assert SosBharat.Rewards.award(u.id, "r_always", {"post", 2}) == 1
      assert SosBharat.Rewards.award(u.id, "missing") == 0
      assert Repo.reload(u).points == 9
    end

    test "leaderboard scores places and caps activity" do
      a = user(city: "Jaipur")
      place(a)
      b = user(city: "Jaipur")
      {:ok, board} = SosBharat.Rewards.leaderboard(b, %{"scope" => "city"})
      [top | _] = board.top
      assert top.id == a.id
      assert top.score == 50
      assert board.me.id == b.id

      assert {:error, {:validation, _}} =
               SosBharat.Rewards.leaderboard(user(city: nil), %{"scope" => "city"})
    end
  end

  describe "policy" do
    alias SosBharat.Policy

    test "nil and blocked users are refused everything" do
      e = sos_event(user())
      assert {:error, _} = Policy.authorize(:view_sos, nil, e)
      assert {:error, _} = Policy.authorize(:view_sos, user(status: "blocked"), e)
      assert :ok = Policy.authorize(:view_sos, Repo.get!(SosBharat.Accounts.User, e.user_id), e)
      assert {:error, :not_found} = Policy.authorize(:unknown_action, user(), e)
    end
  end
end
