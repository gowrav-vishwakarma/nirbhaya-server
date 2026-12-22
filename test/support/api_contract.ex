defmodule SosBharat.ApiContract do
  @moduledoc """
  Checks every JSON answer the server gives in the controller tests against `priv/openapi.json`:
  a missing, renamed, extra or wrongly typed field fails the test that saw it. Answers are also
  recorded in `_build/openapi/`, from which `MIX_ENV=test bin/mix sos.openapi` updates the file.

  The file is ordinary OpenAPI 3.1; only `type`, `properties`, `required`, `items`,
  `additionalProperties`, `anyOf` and `$ref` are checked. `{}` accepts anything.
  """
  @file_path "priv/openapi.json"
  @record_dir "_build/openapi"
  @seen :api_contract_problems

  def file_path, do: @file_path
  def record_dir, do: @record_dir
  def spec, do: @file_path |> File.read!() |> Jason.decode!()

  @doc "Called once from test_helper.exs."
  def start do
    :ets.new(@seen, [:named_table, :public, :duplicate_bag])
    :persistent_term.put(@seen, spec())
    File.mkdir_p!(@record_dir)

    {:ok, io} =
      File.open(Path.join(@record_dir, "tests.ndjson"), [:write, :utf8, :delayed_write])

    :telemetry.attach(@seen, [:phoenix, :endpoint, :stop], &__MODULE__.handle/4, io)
    ExUnit.after_suite(fn _ -> File.close(io) end)
  end

  # A telemetry handler that raises is detached, so problems are kept and raised by `verify!/1`.
  def handle(_event, _times, %{conn: conn}, io) do
    with %{route: "/api/v1" <> _ = route} <-
           Phoenix.Router.route_info(
             SosBharatWeb.Router,
             conn.method,
             conn.request_path,
             conn.host
           ),
         {:ok, entry} <- entry(conn, route) do
      IO.write(io, [Jason.encode!(entry), "\n"])
      for p <- check(:persistent_term.get(@seen), entry), do: :ets.insert(@seen, {self(), p})
    end

    :ok
  rescue
    e -> :ets.insert(@seen, {self(), "contract check crashed: " <> Exception.message(e)})
  end

  @doc "Raises when the test `pid` got an answer that is not in the file."
  def verify!(pid) do
    found = :ets.take(@seen, pid)

    # An empty file is being drafted from recordings.
    case if(:persistent_term.get(@seen)["paths"] == %{}, do: [], else: found)
         |> Enum.map(&elem(&1, 1))
         |> Enum.uniq() do
      [] ->
        :ok

      problems ->
        raise ExUnit.AssertionError,
          message:
            "the server's answer doesn't match #{@file_path}. If the change is meant, run " <>
              "`MIX_ENV=test bin/mix sos.openapi`, review the diff and update the apps.\n  " <>
              Enum.join(problems, "\n  ")
    end
  end

  defp entry(conn, route) do
    json? = conn |> Plug.Conn.get_resp_header("content-type") |> to_string() =~ "json"

    if route in ["/api/v1/openapi.json", "/api/v1/docs", "/api/v1/dev/otp/:phone"] or
         conn.status == 304,
       do: :skip,
       else:
         {:ok,
          %{
            "method" => String.downcase(conn.method),
            "path" => openapi_path(route),
            "status" => to_string(conn.status),
            "query" => conn.query_string |> URI.decode_query() |> Map.keys(),
            "request" => if(is_map(conn.body_params), do: plain(conn.body_params)),
            "body" => if(json?, do: conn.resp_body |> IO.iodata_to_binary() |> Jason.decode!())
          }}
  end

  defp plain(%Plug.Conn.Unfetched{}), do: nil
  defp plain(map), do: map |> Jason.encode!() |> Jason.decode!()

  def openapi_path(route), do: Regex.replace(~r/[:*](\w+)/, route, "{\\1}")

  @doc "Problems of one recorded answer, `[]` when it matches."
  def check(spec, %{"method" => m, "path" => p, "status" => s} = e) do
    where = "#{String.upcase(m)} #{p} #{s}"

    case get_in(spec, ["paths", p, m, "responses"]) do
      nil ->
        ["#{where}: not in the file"]

      responses ->
        response = responses[s] || if(s >= "400", do: responses["default"])
        schema = get_in(response || %{}, ["content", content_type(s), "schema"])

        cond do
          is_nil(response) -> ["#{where}: this status is not in the file"]
          is_nil(e["body"]) and is_nil(schema) -> []
          is_nil(schema) -> ["#{where}: answers JSON, the file says no body"]
          is_nil(e["body"]) -> ["#{where}: no JSON body"]
          true -> spec |> errors(schema, e["body"], "") |> Enum.map(&"#{where} #{&1}")
        end
    end
  end

  def content_type(status) when status >= "400", do: "application/problem+json"
  def content_type(_), do: "application/json"

  defp errors(spec, %{"$ref" => "#/components/schemas/" <> name}, v, at),
    do: errors(spec, spec["components"]["schemas"][name], v, at)

  defp errors(spec, %{"anyOf" => options}, v, at) do
    results = Enum.map(options, &errors(spec, &1, v, at))
    if [] in results, do: [], else: Enum.max_by(results, &Enum.count/1)
  end

  defp errors(spec, schema, v, at) do
    types = List.wrap(schema["type"])

    cond do
      types != [] and not Enum.any?(types, &type?(&1, v)) ->
        [
          "#{at}: expected #{Enum.join(types, " or ")}, got #{v |> inspect() |> String.slice(0, 60)}"
        ]

      is_map(v) ->
        object_errors(spec, schema, v, at)

      is_list(v) and schema["items"] ->
        v |> Enum.flat_map(&errors(spec, schema["items"], &1, at <> "[]")) |> Enum.uniq()

      true ->
        []
    end
  end

  defp object_errors(spec, schema, v, at) do
    props = schema["properties"]
    more = schema["additionalProperties"]
    missing = for k <- schema["required"] || [], not is_map_key(v, k), do: "#{at}.#{k}: missing"

    missing ++
      Enum.flat_map(v, fn {k, x} ->
        cond do
          is_map_key(props || %{}, k) -> errors(spec, props[k], x, "#{at}.#{k}")
          is_map(more) -> errors(spec, more, x, "#{at}.*")
          is_nil(props) -> []
          true -> ["#{at}.#{k}: not in the file"]
        end
      end)
  end

  defp type?("null", v), do: is_nil(v)
  defp type?("string", v), do: is_binary(v)
  defp type?("boolean", v), do: is_boolean(v)
  defp type?("integer", v), do: is_integer(v)
  defp type?("number", v), do: is_number(v)
  defp type?("array", v), do: is_list(v)
  defp type?("object", v), do: is_map(v)
end
