defmodule SosBharat.News.Sources.NewsSource do
  @moduledoc """
  A source of news items. `kind/0` is `"rss"` or `"mediastack"`; `fetch/1` gets the source's
  settings from system_config `news.sources` and returns normalised items:
  `%{title, body, image_url, source_url, categories, is_indian, language, published_at}`.
  """
  @callback kind() :: String.t()
  @callback fetch(settings :: map()) :: {:ok, [map()]} | {:error, term()}

  def impls, do: Application.fetch_env!(:sos_bharat, :news_sources)
end
