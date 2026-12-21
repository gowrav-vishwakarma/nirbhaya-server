defmodule SosBharat.Stubs do
  @moduledoc "Default behaviour of the Mox mocks; tests override with `expect`."

  defmodule Sms do
    @moduledoc false
    @behaviour SosBharat.Sms.SmsProvider
    def send_otp(_phone, _code), do: :ok
  end

  defmodule Push do
    @moduledoc false
    @behaviour SosBharat.Notifications.Push.PushProvider
    def send(_token, _msg), do: :ok
  end

  defmodule Storage do
    @moduledoc false
    @behaviour SosBharat.Media.Storage
    def presign_put(key, ct, _size),
      do:
        {:ok,
         %{
           url: "https://s3.test/bucket/#{key}?sig=x",
           method: "PUT",
           headers: %{"content-type" => ct},
           expires_at: DateTime.utc_now()
         }}

    def exists?(_key), do: true
    def delete(_key), do: :ok
    def public_url(key), do: "https://cdn.test/#{key}"
    def presign_get(key), do: "https://s3.test/bucket/#{key}?get=1"
    def get_object(_profile, _key), do: {:ok, "bytes", "image/webp"}
    def put_object(_profile, _key, _body, _ct), do: :ok
    def delete_object(_profile, _key), do: :ok
  end

  defmodule RoomService do
    @moduledoc false
    @behaviour SosBharat.Media.LiveKit.RoomService
    def delete_room(_room), do: :ok
    def start_egress(_room, _path), do: {:ok, "EG_test"}
    def stop_egress(_id), do: :ok
  end

  defmodule NewsSource do
    @moduledoc false
    @behaviour SosBharat.News.Sources.NewsSource
    def kind, do: "rss"
    def fetch(_settings), do: {:ok, []}
  end

  def stub_all do
    Mox.stub_with(SosBharat.SmsMock, Sms)
    Mox.stub_with(SosBharat.PushMock, Push)
    Mox.stub_with(SosBharat.StorageMock, Storage)
    Mox.stub_with(SosBharat.RoomServiceMock, RoomService)
    Mox.stub_with(SosBharat.NewsSourceMock, NewsSource)
    :ok
  end
end
