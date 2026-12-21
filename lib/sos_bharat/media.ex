defmodule SosBharat.Media do
  @moduledoc "Presigned uploads, ICE (TURN) credentials and 1:1 calls."
  import Ecto.Query
  alias SosBharat.{Clock, Notifications, Repo}
  alias SosBharat.Accounts.User
  alias SosBharat.Media.{Call, Storage, Upload}
  alias SosBharat.Safety.Sos

  @image_types ~w(image/jpeg image/png image/webp)
  @recording_types ~w(audio/mp4 audio/aac audio/mpeg audio/webm audio/ogg video/mp4 video/webm)
  @limits %{
    "avatar" => {@image_types, 5_000_000},
    "post" => {@image_types, 5_000_000},
    "catalog" => {@image_types, 5_000_000},
    "shop" => {@image_types, 5_000_000},
    "news" => {@image_types, 5_000_000},
    "sos_recording" => {@recording_types, 200_000_000}
  }
  @ext %{
    "image/jpeg" => "jpg",
    "image/png" => "png",
    "image/webp" => "webp",
    "audio/mp4" => "m4a",
    "audio/aac" => "aac",
    "audio/mpeg" => "mp3",
    "audio/webm" => "weba",
    "audio/ogg" => "ogg",
    "video/mp4" => "mp4",
    "video/webm" => "webm"
  }

  # ------------------------------------------------------------------ uploads

  @doc "Creates an upload slot and returns presigned PUT details. `actor` is a user or `{:admin, id}`."
  def create_upload(owner_id, params, opts \\ []) do
    purpose = params["purpose"]
    ct = params["content_type"]
    allowed_purposes = Keyword.get(opts, :purposes, ~w(avatar post catalog shop sos_recording))

    with {:ok, size} <- parse_size(params["size"]),
         {:ok, {types, max}} <- purpose_limits(purpose, allowed_purposes),
         :ok <- check(ct in types, :content_type, "must be one of #{Enum.join(types, ", ")}"),
         :ok <- check(size <= max, :size, "must be at most #{max} bytes") do
      key = "#{key_prefix()}#{purpose}/#{owner_id}/#{Ecto.UUID.generate()}.#{@ext[ct]}"

      upload =
        Repo.insert!(%Upload{
          user_id: owner_id,
          key: key,
          purpose: purpose,
          content_type: ct,
          size: size
        })

      {:ok, presigned} = Storage.impl().presign_put(key, ct, size)
      {:ok, upload, presigned}
    end
  end

  defp parse_size(size) when is_integer(size) and size > 0, do: {:ok, size}
  defp parse_size(_), do: {:error, {:validation, %{size: ["must be a positive integer"]}}}

  defp purpose_limits(purpose, allowed) do
    if purpose in allowed and Map.has_key?(@limits, purpose),
      do: {:ok, @limits[purpose]},
      else: {:error, {:validation, %{purpose: ["must be one of #{Enum.join(allowed, ", ")}"]}}}
  end

  defp check(true, _f, _m), do: :ok
  defp check(false, field, msg), do: {:error, {:validation, %{field => [msg]}}}

  # The active profile's folder (as in v2, where stored keys start with S3_PUBLIC_FOLDER).
  defp key_prefix, do: Storage.key_prefix()

  def complete_upload(owner_id, id) do
    with {:ok, upload} <- get_upload(owner_id, id) do
      cond do
        upload.status == "complete" ->
          {:ok, upload}

        Storage.impl().exists?(upload.key) ->
          upload |> Ecto.Changeset.change(status: "complete") |> Repo.update()

        true ->
          {:error, {:unprocessable, "upload_missing", "The file has not been uploaded yet."}}
      end
    end
  end

  defp get_upload(owner_id, id) do
    case to_int(id) do
      nil ->
        {:error, {:validation, %{upload_id: ["is required"]}}}

      :invalid ->
        {:error, {:validation, %{upload_id: ["is invalid"]}}}

      id ->
        case Repo.get(Upload, id) do
          %Upload{user_id: ^owner_id} = u -> {:ok, u}
          _ -> {:error, :not_found}
        end
    end
  end

  defp to_int(nil), do: nil
  defp to_int(id) when is_integer(id) and id > 0, do: id

  defp to_int(id) when is_binary(id) do
    case Integer.parse(id) do
      {i, ""} when i > 0 -> i
      _ -> :invalid
    end
  end

  defp to_int(_), do: :invalid

  @doc "Returns a completed upload of `user` for one of `purposes`."
  def consume_upload(%User{id: uid}, upload_id, purposes) do
    with {:ok, upload} <- complete_upload(uid, upload_id) do
      if upload.purpose in purposes,
        do: {:ok, upload},
        else: {:error, {:validation, %{upload_id: ["has the wrong purpose"]}}}
    end
  end

  @doc "Resolves a list of upload ids to keys (all must be completed uploads of the user)."
  def consume_uploads(%User{} = user, ids, purposes) when is_list(ids) do
    Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, keys} ->
      case consume_upload(user, id, purposes) do
        {:ok, u} -> {:cont, {:ok, keys ++ [u.key]}}
        error -> {:halt, error}
      end
    end)
  end

  def consume_uploads(_user, nil, _), do: {:ok, []}
  def consume_uploads(_user, _, _), do: {:error, {:validation, %{upload_ids: ["must be a list"]}}}

  # ------------------------------------------------------------------ ICE

  @doc "STUN plus time-limited coturn credentials (`use-auth-secret` scheme)."
  def ice_servers(user_id) do
    cfg = Application.fetch_env!(:sos_bharat, :calls)
    ttl = cfg[:ttl_s]
    stun = if cfg[:stun_urls] == [], do: [], else: [%{urls: cfg[:stun_urls]}]

    ice_urls = cfg[:ice_urls] || []

    turn =
      case cfg[:turn_secret] do
        secret when is_binary(secret) and secret != "" and ice_urls != [] ->
          username = "#{System.system_time(:second) + ttl}:#{user_id}"
          credential = :crypto.mac(:hmac, :sha, secret, username) |> Base.encode64()
          [%{urls: ice_urls, username: username, credential: credential}]

        _ ->
          []
      end

    %{ice_servers: stun ++ turn, ttl: ttl}
  end

  # ------------------------------------------------------------------ calls

  def get_call(id), do: Repo.get(Call, id)

  def participant?(%Call{caller_id: a, callee_id: b}, user_id), do: user_id in [a, b]

  def create_call(%User{} = caller, params) do
    with {:ok, callee_id} <- int(params["callee_id"], :callee_id),
         {:ok, sos_id} <- optional_int(params["sos_event_id"], :sos_event_id),
         :ok <- check(callee_id != caller.id, :callee_id, "can't be yourself"),
         %User{} = callee <- Repo.get(User, callee_id) || {:error, :not_found},
         true <- Sos.call_allowed?(caller.id, callee.id, sos_id) || {:error, :forbidden} do
      call =
        Repo.insert!(%Call{
          kind: "p2p",
          caller_id: caller.id,
          callee_id: callee.id,
          sos_event_id: sos_id,
          video: params["video"] == true,
          status: "ringing"
        })

      call = call |> Ecto.Changeset.change(room: "call-#{call.id}") |> Repo.update!()
      payload = call_payload(call, caller)
      Notifications.broadcast(callee.id, "call_incoming", payload)

      Notifications.push(
        callee.id,
        "Incoming call",
        "#{caller.name || "Someone"} is calling you",
        %{type: "call", call_id: call.id, route: "/calls/#{call.id}"},
        sos: not is_nil(sos_id)
      )

      {:ok, call}
    end
  end

  defp int(v, _f) when is_integer(v), do: {:ok, v}

  defp int(v, f) when is_binary(v) do
    case Integer.parse(v) do
      {i, ""} -> {:ok, i}
      _ -> {:error, {:validation, %{f => ["is invalid"]}}}
    end
  end

  defp int(_, f), do: {:error, {:validation, %{f => ["can't be blank"]}}}

  defp optional_int(nil, _), do: {:ok, nil}
  defp optional_int(v, f), do: int(v, f)

  def call_payload(%Call{} = call, caller \\ nil) do
    %{
      id: call.id,
      kind: call.kind,
      status: call.status,
      video: call.video,
      caller_id: call.caller_id,
      callee_id: call.callee_id,
      caller_name: caller && SosBharat.Accounts.User.display_name(caller),
      caller_sos_id: caller && SosBharat.Accounts.SosId.format(caller.sos_id),
      sos_event_id: call.sos_event_id,
      started_at: call.started_at,
      ended_at: call.ended_at
    }
  end

  @doc "accept | decline | end, by a participant."
  def transition_call(%Call{} = call, user_id, action) do
    now = Clock.now()

    changes =
      case {action, call.status, user_id == call.callee_id} do
        {"accept", "ringing", true} -> {:ok, [status: "active", started_at: now]}
        {"decline", "ringing", true} -> {:ok, [status: "declined", ended_at: now]}
        {"end", "ringing", _} -> {:ok, [status: "missed", ended_at: now]}
        {"end", "active", _} -> {:ok, [status: "ended", ended_at: now]}
        {a, _, false} when a in ["accept", "decline"] -> {:error, :forbidden}
        _ -> {:error, {:conflict, "invalid_call_state", "The call is #{call.status}."}}
      end

    with {:ok, changes} <- changes do
      call = call |> Ecto.Changeset.change(changes) |> Repo.update!()
      payload = call_payload(call)

      Enum.each(
        [call.caller_id, call.callee_id],
        &Notifications.broadcast(&1, "call_update", payload)
      )

      SosBharatWeb.Endpoint.broadcast("call:#{call.id}", "call_update", payload)
      {:ok, call}
    end
  end

  def recent_calls(user_id) do
    Repo.all(
      from c in Call,
        where: c.caller_id == ^user_id or c.callee_id == ^user_id,
        order_by: [desc: c.id],
        limit: 20
    )
  end
end
