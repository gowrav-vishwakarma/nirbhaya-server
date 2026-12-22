defmodule SosBharat.Repo.Migrations.SearchRealWords do
  @moduledoc """
  Search for how people really type (docs/api.md §7.2):
  * `sb_norm` also uses one spelling per Hindi/Gujarati letter and Latin digits, drops
    apostrophes and splits "5kg" into "5 kg" (same rules as `Search.Words.normalize/1`)
  * posts are indexed with `sb_norm` too, and the market index covers every kind search shows
  * the bigger word list (`priv/search_words.txt`)
  """
  use Ecto.Migration

  def up do
    execute("""
    CREATE OR REPLACE FUNCTION sb_norm(t text) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE STRICT AS $$
      SELECT btrim(regexp_replace(regexp_replace(
        translate(normalize(lower(t), NFC),
          U&'\\0901\\0A81०१२३४५६७८९૦૧૨૩૪૫૬૭૮૯\\093C\\0ABC\\200C\\200D\\2019' || '''',
          U&'\\0902\\0A8201234567890123456789'),
        '([0-9])([[:alpha:]])', '\\1 \\2', 'g'),
        '[[:punct:][:space:]।॥₹®™°]+', ' ', 'g'))
    $$
    """)

    execute("""
    CREATE OR REPLACE FUNCTION posts_search_update() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      NEW.search :=
        setweight(to_tsvector('simple', coalesce(sb_norm(NEW.title), '')), 'A') ||
        setweight(to_tsvector('simple', coalesce(sb_norm(array_to_string(NEW.tags, ' ')), '')), 'B') ||
        setweight(to_tsvector('simple', coalesce(sb_norm(NEW.body), '')), 'C');
      RETURN NEW;
    END $$;
    """)

    # Rewrites the stored search columns with the new rules.
    execute(
      "UPDATE catalog_items SET title = title, unit_label = unit_label, description = description"
    )

    execute("UPDATE shops SET name = name, category = category, description = description")
    execute("UPDATE posts SET title = title")

    execute("DROP INDEX posts_market_search_index")

    execute("""
    CREATE INDEX posts_market_search_index ON posts USING gin (search)
    WHERE status = 'active' AND kind IN ('business', 'offer', 'job', 'help', 'classified', 'post', 'request', 'event')
    """)

    flush()
    SosBharat.Search.Synonyms.insert_defaults(repo())
  end

  def down, do: raise("not reversible")
end
