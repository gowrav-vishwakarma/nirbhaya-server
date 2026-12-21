defmodule SosBharat.News.Sources.Mediastack do
  @moduledoc """
  mediastack free tier (international news). Needs MEDIASTACK_API_KEY and
  `news.sources.mediastack.enabled = true`. The free tier only offers plain HTTP.
  """
  @behaviour SosBharat.News.Sources.NewsSource

  @allowed ~w(general business entertainment health science sports technology)

  @impl true
  def kind, do: "mediastack"

  @impl true
  def fetch(settings) do
    ms = settings["mediastack"] || %{}
    key = Application.get_env(:sos_bharat, :news)[:mediastack_api_key]

    if ms["enabled"] == true and is_binary(key) do
      categories = (ms["categories"] || @allowed) |> Enum.filter(&(&1 in @allowed))

      case Req.get("http://api.mediastack.com/v1/news",
             params: [
               access_key: key,
               categories: Enum.join(categories, ","),
               countries: "-in",
               limit: 100,
               sort: "published_desc",
               languages: "en"
             ],
             retry: false,
             receive_timeout: 15_000
           ) do
        {:ok, %Req.Response{status: 200, body: %{"data" => data}}} when is_list(data) ->
          {:ok, Enum.map(data, &item/1)}

        other ->
          {:error, {:mediastack, other |> inspect(limit: 2)}}
      end
    else
      {:ok, []}
    end
  end

  defp item(d) do
    published =
      case DateTime.from_iso8601(d["published_at"] || "") do
        {:ok, dt, _} -> dt
        _ -> DateTime.utc_now()
      end

    %{
      title: d["title"],
      body: d["description"] || "",
      source_url: d["url"],
      image_url: d["image"],
      published_at: published,
      categories: [d["category"] || "general"],
      is_indian: false,
      language: d["language"] || "en"
    }
  end
end
