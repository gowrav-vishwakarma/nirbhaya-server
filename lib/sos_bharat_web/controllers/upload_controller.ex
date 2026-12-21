defmodule SosBharatWeb.UploadController do
  use SosBharatWeb, :controller
  alias SosBharat.{Media, RateLimit}

  def create(conn, params) do
    with :ok <- RateLimit.check(:uploads, me(conn).id),
         {:ok, upload, p} <- Media.create_upload(me(conn).id, params) do
      created(conn, %{
        upload_id: upload.id,
        key: upload.key,
        url: p.url,
        method: p.method,
        headers: p.headers,
        expires_at: p.expires_at
      })
    end
  end

  def complete(conn, %{"id" => id}) do
    with {:ok, upload} <- Media.complete_upload(me(conn).id, int_id(id)),
         do: json(conn, Views.upload(upload))
  end
end
