defmodule SosBharat.News.Sources.Rss do
  @moduledoc """
  Free RSS feeds listed in system_config `news.sources.rss` (`[%{url, categories, is_indian}]`).
  Parsed with OTP's xmerl with entity expansion off (no XXE / billion laughs).
  """
  @behaviour SosBharat.News.Sources.NewsSource
  require Logger

  @max_bytes 2_000_000

  @impl true
  def kind, do: "rss"

  @impl true
  def fetch(settings) do
    feeds = settings["rss"] || []

    items =
      Enum.flat_map(feeds, fn feed ->
        case Req.get(feed["url"],
               retry: false,
               receive_timeout: 15_000,
               max_redirects: 3,
               decode_body: false
             ) do
          {:ok, %Req.Response{status: 200, body: body}} when byte_size(body) <= @max_bytes ->
            parse(body, feed)

          other ->
            Logger.warning("[news] rss #{feed["url"]} failed: #{inspect(other, limit: 2)}")
            []
        end
      end)

    {:ok, items}
  end

  @doc false
  def parse(xml, feed) when is_binary(xml) do
    {doc, _} = :xmerl_scan.string(String.to_charlist(xml), quiet: true, allow_entities: false)

    :xmerl_xpath.string(~c"//item", doc)
    |> Enum.map(fn item ->
      %{
        title: text(item, "title"),
        body: item |> text("description") |> strip_html(),
        source_url: text(item, "link"),
        image_url: attr(item, "enclosure/@url") || attr(item, "*[local-name()='content']/@url"),
        published_at: parse_date(text(item, "pubDate")),
        categories: feed["categories"] || ["general"],
        is_indian: Map.get(feed, "is_indian", true),
        language: feed["language"] || "en"
      }
    end)
    |> Enum.filter(&(&1.title not in [nil, ""] and &1.source_url not in [nil, ""]))
  rescue
    e ->
      Logger.warning("[news] rss parse failed: #{Exception.message(e)}")
      []
  catch
    :exit, reason ->
      Logger.warning("[news] rss parse failed: #{inspect(reason, limit: 2)}")
      []
  end

  defp text(node, path) do
    case :xmerl_xpath.string(String.to_charlist(path <> "/text()"), node) do
      [] -> nil
      texts -> texts |> Enum.map_join(fn t -> to_string(elem(t, 4)) end) |> String.trim()
    end
  end

  defp attr(node, path) do
    case :xmerl_xpath.string(String.to_charlist(path), node) do
      [a | _] -> a |> elem(8) |> to_string()
      [] -> nil
    end
  end

  defp strip_html(nil), do: ""

  defp strip_html(s),
    do:
      s
      |> String.replace(~r/<[^>]*>/, " ")
      |> String.replace(~r/\s+/, " ")
      |> String.trim()
      |> String.slice(0, 5000)

  @months ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec)

  @doc false
  def parse_date(nil), do: DateTime.utc_now()

  def parse_date(s) do
    with [_, d, mon, y, h, mi, sec, zone] <-
           Regex.run(
             ~r/(\d{1,2}) (\w{3}) (\d{4}) (\d{2}):(\d{2}):?(\d{2})? ?([+-]\d{4}|GMT|UTC|Z)?/,
             s
           ),
         m when is_integer(m) <- Enum.find_index(@months, &(&1 == mon)),
         {:ok, naive} <-
           NaiveDateTime.new(
             String.to_integer(y),
             m + 1,
             String.to_integer(d),
             String.to_integer(h),
             String.to_integer(mi),
             if(sec == "", do: 0, else: String.to_integer(sec))
           ) do
      offset =
        case zone do
          <<sign, hh::binary-size(2), mm::binary-size(2)>> ->
            (String.to_integer(hh) * 3600 + String.to_integer(mm) * 60) *
              if(sign == ?-, do: -1, else: 1)

          _ ->
            0
        end

      naive |> DateTime.from_naive!("Etc/UTC") |> DateTime.add(-offset)
    else
      _ -> DateTime.utc_now()
    end
  end
end
