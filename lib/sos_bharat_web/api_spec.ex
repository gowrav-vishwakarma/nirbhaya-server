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
      responses: %{
        "default" => %Response{
          description: "application/json or application/problem+json (see docs/api.md)"
        }
      }
    }
  end
end
