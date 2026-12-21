defmodule SosBharatWeb.Admin.SearchController do
  @moduledoc "Admin: search synonyms (docs/api.md §7.2), permission `config.write`."
  use SosBharatWeb, :controller
  alias SosBharat.AuditLog
  alias SosBharat.Search.{Synonym, Synonyms}

  defp permit(conn), do: Policy.authorize(:admin, admin(conn), "config.write")

  defp audit(conn, action, s),
    do:
      AuditLog.record(
        {:admin, admin(conn).id},
        action,
        {:search_synonym, s.id},
        %{
          term: s.term,
          canonical: s.canonical
        },
        ip(conn)
      )

  def index(conn, params) do
    with :ok <- permit(conn),
         {:ok, rows, next} <- Synonyms.list(params),
         do: json(conn, Views.page(rows, next, &Views.synonym/1))
  end

  def create(conn, params) do
    with :ok <- permit(conn),
         {:ok, s} <- Synonyms.create(params) do
      audit(conn, "search_synonym.created", s)
      created(conn, Views.synonym(s))
    end
  end

  def update(conn, %{"id" => id} = params) do
    with :ok <- permit(conn),
         {:ok, s} <- fetch(id),
         {:ok, s} <- Synonyms.update(s, params) do
      audit(conn, "search_synonym.updated", s)
      json(conn, Views.synonym(s))
    end
  end

  def delete(conn, %{"id" => id}) do
    with :ok <- permit(conn),
         {:ok, s} <- fetch(id),
         {:ok, s} <- Synonyms.delete(s) do
      audit(conn, "search_synonym.deleted", s)
      send_resp(conn, 204, "")
    end
  end

  defp fetch(id) do
    case Integer.parse(to_string(id)) do
      {n, ""} ->
        case Synonyms.get(n) do
          %Synonym{} = s -> {:ok, s}
          nil -> {:error, :not_found}
        end

      _ ->
        {:error, :not_found}
    end
  end
end
