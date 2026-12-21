defmodule SosBharatWeb.MediaController do
  @moduledoc """
  Local-disk storage endpoints (only when `STORAGE=local`): the signed PUT that stands in for
  an S3 presigned URL, and file serving under /media.
  """
  use SosBharatWeb, :controller
  alias SosBharat.Media.Storage.Local
  alias SosBharatWeb.Problem

  plug :local_only

  defp local_only(conn, _) do
    if SosBharat.Media.Storage.impl() == Local,
      do: conn,
      else: Problem.send(conn, 404, "not_found")
  end

  # sobelow_skip ["Traversal.SendFile", "XSS.ContentType"]
  def show(conn, %{"key" => parts}) do
    key = Enum.join(parts, "/")

    with {:ok, path} <- Local.path(key), true <- File.regular?(path) do
      conn
      |> put_resp_header("cache-control", "public, max-age=86400")
      |> put_resp_header("content-security-policy", "default-src 'none'")
      |> put_resp_content_type(MIME.from_path(path), nil)
      |> send_file(200, path)
    else
      _ -> Problem.send(conn, 404, "not_found")
    end
  end

  # sobelow_skip ["Traversal.FileModule"]
  def upload(conn, %{"key" => parts} = params) do
    key = Enum.join(parts, "/")
    ct = conn |> get_req_header("content-type") |> List.first()

    with true <- ct == params["ct"],
         {:ok, size} <-
           Local.verify(key, params["ct"], params["size"], params["exp"], params["sig"]),
         {:ok, path} <- Local.path(key),
         {:ok, body, conn} <- read_all(conn, size),
         true <- byte_size(body) == size do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, body)
      send_resp(conn, 200, "")
    else
      {:too_large, conn} ->
        Problem.send(conn, 413, "too_large")

      _ ->
        Problem.send(
          conn,
          403,
          "invalid_signature",
          "The upload URL is invalid or expired, or the file does not match."
        )
    end
  end

  defp read_all(conn, max, acc \\ []) do
    case read_body(conn, length: 1_000_000, read_length: 1_000_000) do
      {:ok, chunk, conn} ->
        check([acc, chunk], max, conn, :done)

      {:more, chunk, conn} ->
        with {:ok, acc, conn} <- check([acc, chunk], max, conn, :more),
             do: read_all(conn, max, acc)

      error ->
        error
    end
  end

  defp check(acc, max, conn, state) do
    cond do
      IO.iodata_length(acc) > max -> {:too_large, conn}
      state == :done -> {:ok, IO.iodata_to_binary(acc), conn}
      true -> {:ok, acc, conn}
    end
  end
end
