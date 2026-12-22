defmodule SosBharatWeb.ApiSpec do
  @moduledoc """
  OpenAPI 3 document served at /api/v1/openapi.json (Swagger UI at /api/v1/docs in dev).
  Paths are generated from the router so the document never drifts from the real routes;
  payload shapes are described in docs/api.md and validated by changesets.
  """
  alias OpenApiSpex.{
    Components,
    Info,
    OpenApi,
    Operation,
    PathItem,
    Response,
    Schema,
    SecurityScheme,
    Server
  }

  @behaviour OpenApi

  @impl OpenApi
  def spec do
    %OpenApi{
      openapi: "3.1.0",
      info: %Info{
        title: "SOS Bharat API",
        version: "1.0.0",
        description: "See docs/api.md for payloads."
      },
      servers: [%Server{url: "/"}],
      paths: paths(),
      components: %Components{
        securitySchemes: %{
          "bearer" => %SecurityScheme{type: "http", scheme: "bearer", bearerFormat: "JWT"},
          "admin" => %SecurityScheme{
            type: "http",
            scheme: "bearer",
            bearerFormat: "JWT (admin audience)"
          }
        },
        schemas: %{
          "Problem" => %Schema{
            type: :object,
            properties: %{
              type: %Schema{type: :string},
              title: %Schema{type: :string},
              status: %Schema{type: :integer},
              code: %Schema{type: :string},
              detail: %Schema{type: :string},
              errors: %Schema{type: :object}
            }
          }
        }
      }
    }
    |> OpenApiSpex.resolve_schema_modules()
  end

  @public_prefixes ~w(/api/v1/config /api/v1/business-categories /api/v1/places/search /api/v1/places/districts
    /api/v1/stats/trust
    /api/v1/auth/otp /api/v1/auth/verify /api/v1/auth/refresh /api/v1/news /api/v1/admin/auth/login
    /api/v1/admin/auth/refresh /api/v1/admin/auth/logout /api/v1/admin/auth/setup /health
    /api/v1/shops /api/v1/search)

  defp paths do
    SosBharatWeb.Router
    |> Phoenix.Router.routes()
    |> Enum.filter(
      &(is_atom(&1.plug) and String.starts_with?(Atom.to_string(&1.plug), "Elixir.SosBharatWeb."))
    )
    |> Enum.group_by(&openapi_path(&1.path))
    |> Map.new(fn {path, routes} ->
      ops =
        Map.new(routes, fn r ->
          {r.verb, operation(r, path)}
        end)

      {path, struct(PathItem, ops)}
    end)
  end

  defp openapi_path(path), do: Regex.replace(~r/:(\w+)|\*(\w+)/, path, "{\\1\\2}")

  defp operation(route, path) do
    controller =
      route.plug |> Module.split() |> List.last() |> String.replace_suffix("Controller", "")

    admin? = String.starts_with?(path, "/api/v1/admin")

    public? =
      Enum.any?(@public_prefixes, &String.starts_with?(path, &1)) or
        path in ["/api/v1/posts/{id}", "/api/v1/users/{id}"]

    %Operation{
      operationId: "#{if admin?, do: "Admin", else: ""}#{controller}.#{route.plug_opts}",
      summary: "#{route.verb |> to_string() |> String.upcase()} #{path}",
      tags: [if(admin?, do: "admin: #{controller}", else: controller)],
      security:
        cond do
          public? -> []
          admin? -> [%{"admin" => []}]
          true -> [%{"bearer" => []}]
        end,
      responses:
        Map.merge(
          %{
            "default" => %Response{
              description: "application/json or application/problem+json (see docs/api.md)"
            }
          },
          success_response(route.verb, path)
        )
    }
  end

  # ---------------------------------------------------------------- response shapes
  #
  # Shapes for the responses the app reads, checked against its fake backend by the app's
  # contract test (frontend-v2 test/contract). Added per endpoint as they are written down.

  defp success_response(verb, path) do
    case Map.get(response_schemas(), {verb, path}) do
      nil ->
        %{}

      schema ->
        %{
          "200" => %Response{
            description: "OK",
            content: %{"application/json" => %OpenApiSpex.MediaType{schema: schema}}
          }
        }
    end
  end

  defp str, do: %Schema{type: :string}
  defp nstr, do: %Schema{type: [:string, :null]}
  defp int, do: %Schema{type: :integer}
  defp nint, do: %Schema{type: [:integer, :null]}
  defp bool, do: %Schema{type: :boolean}
  defp obj(props, required), do: %Schema{type: :object, properties: props, required: required}

  defp page(item),
    do: obj(%{data: %Schema{type: :array, items: item}, next_cursor: nstr()}, [:data])

  defp user_summary,
    do: obj(%{id: int(), name: str(), sos_id: nstr(), avatar_url: nstr()}, [:id, :name])

  defp grant do
    obj(
      %{
        id: int(),
        rank: nstr(),
        level: str(),
        label: nstr(),
        state: nstr(),
        district_code: nint(),
        status: %Schema{type: :string, enum: ["active", "suspended", "revoked"]},
        suspended_until: nstr(),
        reason: nstr(),
        rights: %Schema{type: :array, items: str()},
        removed_rights: %Schema{type: :array, items: str()},
        rank_since: nstr()
      },
      [:id, :rank, :level, :status, :rights]
    )
  end

  defp mod_action do
    obj(
      %{
        id: int(),
        action: str(),
        rank: str(),
        grant_id: nint(),
        target_type: str(),
        target_id: int(),
        state: nstr(),
        district_code: nint(),
        reason: nstr(),
        meta: %Schema{type: [:object, :null]},
        moderator: %Schema{oneOf: [user_summary(), %Schema{type: :null}]},
        reversed: bool(),
        reversed_at: nstr(),
        reverse_reason: nstr(),
        inserted_at: str()
      },
      [:id, :action, :rank, :target_type, :target_id, :reversed]
    )
  end

  defp report do
    obj(
      %{
        id: int(),
        reason: str(),
        status: str(),
        inserted_at: str(),
        reporter: %Schema{oneOf: [user_summary(), %Schema{type: :null}]},
        post: %Schema{type: [:object, :null]}
      },
      [:id, :reason, :post]
    )
  end

  defp response_schemas do
    action = mod_action()

    %{
      {:get, "/api/v1/mod/me"} =>
        obj(
          %{
            enabled: bool(),
            moderator: bool(),
            grant: %Schema{oneOf: [grant(), %Schema{type: :null}]},
            rights: %Schema{type: :array, items: str()},
            mute_max_hours: int(),
            cap: obj(%{limit: int(), used: int(), left: int()}, [:limit, :used, :left])
          },
          [:enabled, :moderator, :rights, :mute_max_hours, :cap]
        ),
      {:get, "/api/v1/mod/reports"} => page(report()),
      {:get, "/api/v1/mod/actions"} => page(action),
      {:post, "/api/v1/mod/reports/{id}/resolve"} => action,
      {:post, "/api/v1/mod/posts/{id}/hold"} => action,
      {:post, "/api/v1/mod/users/{id}/mute"} => action,
      {:post, "/api/v1/mod/moderators/{id}/flag"} => action,
      {:post, "/api/v1/mod/actions/{id}/reverse"} => action
    }
  end
end
