Mox.defmock(SosBharat.SmsMock, for: SosBharat.Sms.SmsProvider)
Mox.defmock(SosBharat.PushMock, for: SosBharat.Notifications.Push.PushProvider)
Mox.defmock(SosBharat.StorageMock, for: SosBharat.Media.Storage)
Mox.defmock(SosBharat.RoomServiceMock, for: SosBharat.Media.LiveKit.RoomService)
Mox.defmock(SosBharat.NewsSourceMock, for: SosBharat.News.Sources.NewsSource)

ExUnit.start()
SosBharat.ApiContract.start()
Ecto.Adapters.SQL.Sandbox.mode(SosBharat.Repo, :manual)
