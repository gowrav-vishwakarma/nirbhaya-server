defmodule SosBharat.Pagination do
  @moduledoc """
  Opaque keyset cursors: `{data, next_cursor}`. A cursor is url-safe base64 of a JSON list.
  """

  @max 50
  @default 20

  def limit(params, default \\ @default) do
    case Integer.parse(to_string(Map.get(params, "limit", default))) do
      {n, ""} when n >= 1 -> min(n, @max)
      _ -> default
    end
  end

  def encode(nil), do: nil
  def encode(values), do: values |> Jason.encode!() |> Base.url_encode64(padding: false)

  def decode(nil), do: {:ok, nil}
  def decode(""), do: {:ok, nil}

  def decode(cursor) when is_binary(cursor) do
    with {:ok, json} <- Base.url_decode64(cursor, padding: false),
         {:ok, values} when is_list(values) <- Jason.decode(json) do
      {:ok, values}
    else
      _ -> {:error, :bad_cursor}
    end
  end

  def decode(_), do: {:error, :bad_cursor}

  @doc "A time read from a cursor."
  def cursor_time(text) do
    case DateTime.from_iso8601(text) do
      {:ok, at, _} -> {:ok, at}
      _ -> {:error, :bad_cursor}
    end
  end

  @doc """
  Simple id-descending pagination over an Ecto query. Fetches `limit + 1` rows to know
  whether there is a next page.
  """
  def by_id_desc(query, params, repo \\ SosBharat.Repo) do
    require Ecto.Query
    limit = limit(params)

    with {:ok, cursor} <- decode(params["cursor"]) do
      query =
        case cursor do
          [id] when is_integer(id) -> Ecto.Query.where(query, [r], r.id < ^id)
          _ -> query
        end

      rows =
        query
        |> Ecto.Query.order_by([r], desc: r.id)
        |> Ecto.Query.limit(^(limit + 1))
        |> repo.all()

      page(rows, limit, &[&1.id])
    end
  end

  @doc "Splits `limit + 1` rows into `{:ok, rows, next_cursor}`."
  def page(rows, limit, cursor_fun) do
    if length(rows) > limit do
      rows = Enum.take(rows, limit)
      {:ok, rows, encode(cursor_fun.(List.last(rows)))}
    else
      {:ok, rows, nil}
    end
  end
end
