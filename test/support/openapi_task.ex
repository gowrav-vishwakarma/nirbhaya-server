defmodule Mix.Tasks.Sos.Openapi do
  @shortdoc "Updates priv/openapi.json from the answers recorded by the tests"
  @moduledoc """
  `MIX_ENV=test bin/mix sos.openapi`, after a full `bin/mix test` (and, for the widest picture,
  the browser tests of the app and the admin; both record in `_build/openapi/`).

  It only adds: new endpoints, fields, types and "may be missing". Read the diff. A field that is
  gone from the server is taken out of the file by hand. Titles, descriptions and enums written by
  hand are kept.
  """
  use Mix.Task
  alias SosBharat.ApiContract

  # Named shapes: an object with these keys (`:only` = exactly these). The first match wins.
  @shapes [
    {"LatLng", {:only, ~w(lat lng)}},
    {"UserCard", {:only, ~w(id sos_id display_name avatar_url badges)}},
    {"UserSummary", {:only, ~w(id name sos_id avatar_url)}},
    {"Place", {:only, ~w(id name kind location inserted_at)}},
    {"PublicUser", ~w(display_name profession is_ambassador shop)},
    {"AdminAppUser", ~w(sos_share_video daily_post_limit last_seen_at)},
    {"Me", ~w(sos_share_video daily_post_limit)},
    {"AdminPost", ~w(media_urls likes_count reports_count)},
    {"Post", ~w(media_urls likes_count)},
    {"Comment", ~w(post_id replies_count)},
    {"OwnerShop", ~w(opening_hours phone_public whatsapp_orders_ack_at)},
    {"Shop", ~w(opening_hours phone_public)},
    {"ShopCard", ~w(delivers_here rating_avg)},
    {"CatalogItem", ~w(section_id max_per_order)},
    {"Order", ~w(subtotal_paise status_history)},
    {"SosDetails", ~w(trigger_source media_room responders)},
    {"SosEvent", ~w(trigger_source media_room)},
    {"SosAlert", ~w(sos_event_id kind seen_at)},
    {"Responder", ~w(eta_s accepted_at arrived_at)},
    {"Contact", ~w(added_via on_app)},
    {"AdminNews", ~w(source_url is_emergency translations)},
    {"News", ~w(source_url is_emergency)},
    {"Moderator", ~w(rights removed_rights actions_30d)},
    {"ModeratorGrant", ~w(rights removed_rights)},
    {"ModAction", ~w(target_type reversed)},
    {"Nomination", ~w(rank decided_at points)},
    {"Report", ~w(reporter escalated_at)},
    {"Admin", ~w(totp_enabled setup_pending)},
    {"AuditEntry", ~w(actor_type action ip)},
    {"Trip", ~w(share_with expected_arrival_at destination)},
    {"LeaderboardRow", ~w(breakdown is_me)},
    {"Problem", ~w(type title status code)}
  ]

  # Named by the field they are in: their keys depend on the kind.
  @named_fields %{"delivery_charge" => "DeliveryCharge"}

  # Where a shape's fields come from: a column that may be NULL is a field that may be null.
  @tables %{
    "Place" => "places",
    "PublicUser" => "users",
    "AdminAppUser" => "users",
    "Me" => "users",
    "UserCard" => "users",
    "UserSummary" => "users",
    "AdminPost" => "posts",
    "Post" => "posts",
    "Comment" => "comments",
    "OwnerShop" => "shops",
    "Shop" => "shops",
    "ShopCard" => "shops",
    "CatalogItem" => "catalog_items",
    "Order" => "orders",
    "SosDetails" => "sos_events",
    "SosEvent" => "sos_events",
    "SosAlert" => "sos_alerts",
    "Responder" => "responders",
    "Contact" => "emergency_contacts",
    "AdminNews" => "news",
    "News" => "news",
    "Moderator" => "moderator_grants",
    "ModeratorGrant" => "moderator_grants",
    "ModAction" => "moderation_actions",
    "Nomination" => "moderator_nominations",
    "Report" => "post_reports",
    "Admin" => "admins",
    "AuditEntry" => "audit_log",
    "Trip" => "trips"
  }

  # Null for reasons a column can't tell (hidden phone, deleted author, not asked for).
  @nullable %{
    "Post" => ~w(location distance_km video_url whatsapp contact_phone top_comment user),
    "AdminPost" => ~w(location distance_km video_url whatsapp contact_phone top_comment user),
    "Comment" => ~w(user),
    "Shop" => ~w(whatsapp phone),
    "OwnerShop" => ~w(whatsapp phone),
    "ShopCard" => ~w(whatsapp distance_m delivery_quote_preview),
    "Contact" => ~w(phone contact_user),
    "Order" => ~w(delivery_address_text delivery_location buyer),
    "SosEvent" => ~w(raised_by),
    "SosDetails" => ~w(raised_by owner),
    "SosAlert" => ~w(sos_event),
    "ModAction" => ~w(moderator),
    "Nomination" => ~w(user),
    "Moderator" => ~w(user),
    "Report" => ~w(reporter post),
    "Me" => ~w(home_cell counts muted_until),
    "AdminAppUser" => ~w(home_cell counts muted_until),
    "PublicUser" => ~w(shop),
    "Admin" => ~w(role permissions)
  }

  # Objects whose keys depend on the data. "value" is a setting: anything.
  @free ~w(meta details conditions profile socials errors headers store_urls features opening_hours
    names by_status firebase_web)
  @anything ~w(value)
  # May be null anywhere, also where the tests never saw it.
  @maybe_null ~w(next_cursor avatar_url logo_url cover_url image_url video_url sos_id profession unit_label
    mrp_paise note text eta_s distance_m app_version last_seen_at ended_at started_at median_first_accept_s
    sos_event_id caller_name caller_sos_id error finished_at)
  # The type of a field the tests only saw as null or as an empty list.
  @types %{
    "accuracy_m" => {"number", true},
    "counts" => {"object", :free},
    "firebase_web" => {"object", :free},
    "badges" => {"array", %{"string" => "text"}},
    "tags" => {"array", %{"string" => "text"}},
    "location" => {{:ref, "LatLng"}, true}
  }
  @iso ~r/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d/

  @impl true
  def run(_) do
    Mix.Task.run("app.start")
    spec = ApiContract.spec()

    Process.put(
      :shapes,
      Map.new(spec["components"]["schemas"] || %{}, fn {k, v} -> {k, parse(v)} end)
    )

    entries =
      for file <- Path.wildcard(ApiContract.record_dir() <> "/*.ndjson"),
          line <- File.stream!(file),
          do: Jason.decode!(line)

    routes = routes()

    paths =
      entries
      |> Enum.group_by(&{&1["path"], &1["method"]})
      |> Enum.filter(fn {key, _} -> is_map_key(routes, key) end)
      |> Enum.reduce(spec["paths"], fn {{path, method} = key, es}, acc ->
        op = operation(get_in(acc, [path, method]) || %{}, path, routes[key], es)
        Map.update(acc, path, %{method => op}, &Map.put(&1, method, op))
      end)

    shapes = Map.new(Process.get(:shapes), fn {k, s} -> {k, s |> nullable(k) |> build()} end)

    out = %{
      "openapi" => "3.1.0",
      "info" =>
        spec["info"] ||
          %{
            "title" => "SOS Bharat API",
            "version" => "1.0.0",
            "description" =>
              "Checked against the real server by its tests. Rules and reasons: docs/api.md."
          },
      "servers" => [%{"url" => "/"}],
      "paths" => paths,
      "components" => %{
        "schemas" => shapes,
        "securitySchemes" => %{
          "user" => %{"type" => "http", "scheme" => "bearer", "bearerFormat" => "JWT"},
          "admin" => %{"type" => "http", "scheme" => "bearer", "bearerFormat" => "JWT (admin)"}
        }
      }
    }

    File.write!(ApiContract.file_path(), [pretty(out), "\n"])

    Mix.shell().info(
      "#{map_size(paths)} paths, #{map_size(shapes)} shapes, #{length(entries)} answers read"
    )
  end

  # Sorted keys keep the diff small.
  defp pretty(v), do: v |> sorted() |> Jason.encode!(pretty: true)

  defp sorted(m) when is_map(m),
    do: m |> Enum.sort() |> Enum.map(fn {k, v} -> {k, sorted(v)} end) |> Jason.OrderedObject.new()

  defp sorted(l) when is_list(l), do: Enum.map(l, &sorted/1)
  defp sorted(v), do: v

  defp routes do
    for %{path: "/api/v1/" <> _ = p, verb: v, plug: plug, plug_opts: action} <-
          SosBharatWeb.Router.__routes__(),
        String.starts_with?(inspect(plug), "SosBharatWeb."),
        not String.starts_with?(p, "/api/v1/dev/"),
        into: %{} do
      name = plug |> Module.split() |> List.last() |> String.replace_suffix("Controller", "")
      {{ApiContract.openapi_path(p), to_string(v)}, {name, action, open?(v, p)}}
    end
  end

  # Does it answer without signing in? Asked from the router's own plugs.
  defp open?(verb, path) do
    %{pipe_through: pipes} =
      Phoenix.Router.route_info(
        SosBharatWeb.Router,
        verb |> to_string() |> String.upcase(),
        path,
        ""
      )

    :user not in pipes and :admin not in pipes
  end

  defp operation(old, path, {controller, action, open?}, entries) do
    admin? = String.starts_with?(path, "/api/v1/admin")
    {good, bad} = Enum.split_with(entries, &(&1["status"] < "400"))
    bad |> Enum.filter(& &1["body"]) |> Enum.each(&infer(&1["body"]))

    responses =
      good
      |> Enum.group_by(& &1["status"], & &1["body"])
      |> Enum.reduce(old["responses"] || %{}, fn {status, bodies}, acc ->
        Map.put(acc, status, response(acc[status], status, bodies))
      end)
      |> Map.put("default", %{
        "description" => "Error",
        "content" => %{
          "application/problem+json" => %{"schema" => %{"$ref" => "#/components/schemas/Problem"}}
        }
      })

    in_path =
      for [_, n] <- Regex.scan(~r/\{(\w+)\}/, path),
          do: %{
            "name" => n,
            "in" => "path",
            "required" => true,
            "schema" => %{"type" => "string"}
          }

    old_query = Enum.filter(old["parameters"] || [], &(&1["in"] == "query"))
    known = Enum.map(old_query, & &1["name"])

    query =
      for n <- good |> Enum.flat_map(& &1["query"]) |> Enum.uniq(),
          n not in known,
          do: %{"name" => n, "in" => "query", "schema" => %{"type" => "string"}}

    %{
      "operationId" => "#{if admin?, do: "Admin"}#{controller}.#{action}",
      "tags" => [if(admin?, do: "Admin: ", else: "") <> controller],
      "security" => if(open?, do: [], else: [%{if(admin?, do: "admin", else: "user") => []}]),
      "responses" => responses
    }
    |> Map.merge(Map.take(old, ~w(summary description)))
    |> put("parameters", in_path ++ Enum.sort_by(old_query ++ query, & &1["name"]))
    |> put("requestBody", request(old["requestBody"], good))
  end

  defp put(map, _k, empty) when empty in [nil, []], do: map
  defp put(map, k, v), do: Map.put(map, k, v)

  defp response(old, status, bodies) do
    was = get_in(old || %{}, ["content", "application/json", "schema"])
    seen = bodies |> Enum.reject(&is_nil/1) |> Enum.map(&infer/1)
    base = %{"description" => if(status == "204", do: "Done", else: "OK")}

    if seen == [] and is_nil(was),
      do: base,
      else:
        Map.put(base, "content", %{
          "application/json" => %{"schema" => Enum.reduce(seen, parse(was), &merge/2) |> build()}
        })
  end

  # Which fields may be sent. None is marked required: the server's own checks say so (422).
  defp request(old, entries) do
    was = get_in(old || %{}, ["content", "application/json", "schema"])
    sent = for %{"request" => r} when is_map(r) and r != %{} <- entries, do: infer_plain(r)

    if sent == [] and is_nil(was),
      do: nil,
      else: %{
        "content" => %{
          "application/json" => %{
            "schema" => Enum.reduce(sent, parse(was), &merge/2) |> optional() |> build()
          }
        }
      }
  end

  # ---------------------------------------------------------------- shapes
  #
  # While merging, a schema is a map of what was seen: %{"string" => format, "integer" => true,
  # "null" => true, "array" => items, "object" => {props, required} | :free, {:ref, name} => true}.
  # `%{}` = nothing seen yet; `%{any: true}` = anything.

  defp infer(v), do: infer(v, &shape/1)
  defp infer_plain(v), do: infer(v, fn _ -> nil end)

  defp infer(nil, _), do: %{"null" => true}
  defp infer(v, _) when is_boolean(v), do: %{"boolean" => true}
  defp infer(v, _) when is_integer(v), do: %{"integer" => true}
  defp infer(v, _) when is_float(v), do: %{"number" => true}

  defp infer(v, _) when is_binary(v),
    do: %{"string" => if(Regex.match?(@iso, v), do: "date-time", else: "text")}

  defp infer(v, name) when is_list(v),
    do: %{"array" => v |> Enum.map(&infer(&1, name)) |> Enum.reduce(%{}, &merge/2)}

  defp infer(v, name) when is_map(v) do
    props =
      Map.new(v, fn
        {k, _} when k in @anything -> {k, %{any: true}}
        {k, x} when k in @free and is_map(x) -> {k, %{"object" => :free}}
        {k, x} -> {k, infer(x, field_name(name, k))}
      end)

    seen = %{"object" => {props, Map.keys(v)}}

    case name.(v) do
      nil ->
        seen

      ref ->
        all = Process.get(:shapes)
        Process.put(:shapes, Map.put(all, ref, merge(all[ref] || %{}, seen)))
        %{{:ref, ref} => true}
    end
  end

  # `name` finds the shape of an object; for these fields it is known.
  defp field_name(name, k) do
    known = @named_fields[k]
    named? = known && name.(%{"lat" => 0, "lng" => 0})
    # Its parts (`slabs`) stay unnamed.
    if named?, do: fn v -> if(is_map_key(v, "type"), do: known) end, else: name
  end

  defp shape(v) do
    Enum.find_value(@shapes, fn
      {name, {:only, keys}} -> if Enum.sort(keys) == Enum.sort(Map.keys(v)), do: name
      {name, keys} -> if Enum.all?(keys, &is_map_key(v, &1)), do: name
    end)
  end

  defp merge(%{any: true}, _), do: %{any: true}
  defp merge(_, %{any: true}), do: %{any: true}

  defp merge(a, b) do
    Map.merge(a, b, fn
      "string", x, y ->
        if x == y, do: x, else: "text"

      "array", x, y ->
        merge(x, y)

      "object", :free, _ ->
        :free

      "object", _, :free ->
        :free

      "object", {p, r}, {q, s} ->
        {Map.merge(p, q, fn _, x, y -> merge(x, y) end), Enum.filter(r, &(&1 in s))}

      _, x, _ ->
        x
    end)
  end

  defp optional(%{"object" => {props, _}} = s),
    do: %{s | "object" => {Map.new(props, fn {k, v} -> {k, optional(v)} end), []}}

  defp optional(%{"array" => items} = s), do: %{s | "array" => optional(items)}
  defp optional(s), do: s

  defp nullable(%{"object" => {props, req}} = s, name) do
    columns = if t = @tables[name], do: null_columns(t), else: []
    extra = @nullable[name] || []

    null? = fn k ->
      k in extra or k in columns or String.replace_suffix(k, "_url", "_key") in columns or
        (k == "location" and "geo" in columns)
    end

    props =
      Map.new(props, fn {k, v} -> {k, if(null?.(k), do: merge(v, %{"null" => true}), else: v)} end)

    %{s | "object" => {props, req}}
  end

  defp nullable(s, _), do: s

  defp null_columns(table) do
    sql =
      "SELECT column_name FROM information_schema.columns WHERE table_name = $1 AND is_nullable = 'YES'"

    exists = SosBharat.Repo.query!("SELECT to_regclass($1) IS NOT NULL", [table]).rows == [[true]]
    unless exists, do: Mix.raise("no table #{table}")
    SosBharat.Repo.query!(sql, [table]).rows |> List.flatten()
  end

  # ---------------------------------------------------------------- to and from JSON Schema

  defp build(%{any: true}), do: %{}

  defp build(s) do
    s = if s["number"], do: Map.delete(s, "integer"), else: s

    {complex, plain} =
      Enum.split_with(s, fn {k, _} -> k in ["object", "array"] or is_tuple(k) end)

    types = plain |> Enum.map(&elem(&1, 0)) |> Enum.sort_by(&{&1 == "null", &1})

    case {complex, types} do
      {[], []} -> %{}
      {[], _} -> simple(types, s)
      {[one], []} -> build_one(one)
      {[{k, _} = one], ["null"]} when is_binary(k) -> Map.put(build_one(one), "type", [k, "null"])
      _ -> %{"anyOf" => Enum.map(complex, &build_one/1) ++ Enum.map(types, &simple([&1], s))}
    end
  end

  defp simple(types, s) do
    type = if match?([_], types), do: hd(types), else: types
    base = %{"type" => type}

    if "string" in types and s["string"] == "date-time",
      do: Map.put(base, "format", "date-time"),
      else: base
  end

  defp settle(%{any: true} = v, _), do: v

  defp settle(v, k) do
    v = if k in @maybe_null, do: Map.put(v, "null", true), else: v

    cond do
      t = unseen?(k, v) && @types[k] ->
        Map.put(v, elem(t, 0), elem(t, 1))

      v != %{"null" => true} ->
        v

      String.ends_with?(k, "_at") or k in ~w(delete_after muted_until suspended_until) ->
        Map.put(v, "string", "date-time")

      k =~ ~r/(_id|_s|_m|_paise|_code|^total|^rating)$/ ->
        Map.put(v, "integer", true)

      true ->
        Map.put(v, "string", "text")
    end
  end

  defp unseen?("accuracy_m", _), do: true
  defp unseen?(_, v), do: Map.delete(v, "null") in [%{}, %{"array" => %{}}]

  defp build_one({{:ref, name}, _}), do: %{"$ref" => "#/components/schemas/#{name}"}
  defp build_one({"array", items}), do: %{"type" => "array", "items" => build(items)}
  defp build_one({"object", :free}), do: %{"type" => "object"}

  defp build_one({"object", {props, req}}) do
    props = Map.new(props, fn {k, v} -> {k, v |> settle(k) |> build()} end)
    base = %{"type" => "object", "properties" => props}
    if req == [], do: base, else: Map.put(base, "required", Enum.sort(req))
  end

  defp parse(nil), do: %{}
  defp parse(s) when s == %{}, do: %{any: true}
  defp parse(%{"$ref" => "#/components/schemas/" <> name}), do: %{{:ref, name} => true}
  defp parse(%{"anyOf" => l}), do: l |> Enum.map(&parse/1) |> Enum.reduce(&merge/2)

  defp parse(%{"type" => types} = s) do
    Map.new(List.wrap(types), fn
      "string" ->
        {"string", s["format"] || "text"}

      "array" ->
        {"array", if(s["items"] == %{}, do: %{}, else: parse(s["items"]))}

      "object" ->
        {"object",
         if(p = s["properties"],
           do: {Map.new(p, fn {k, v} -> {k, parse(v)} end), s["required"] || []},
           else: :free
         )}

      t ->
        {t, true}
    end)
  end
end
