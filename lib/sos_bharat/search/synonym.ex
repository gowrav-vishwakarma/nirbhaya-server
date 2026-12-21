defmodule SosBharat.Search.Synonym do
  @moduledoc "A search synonym: `term` (unique) belongs to the group `canonical`. Both normalised."
  use SosBharat.Schema

  alias SosBharat.Search.Synonyms

  schema "search_synonyms" do
    field :term, :string
    field :canonical, :string
    timestamps()
  end

  def changeset(s, params) do
    s
    |> cast(params, [:term, :canonical])
    |> update_change(:term, &Synonyms.normalize/1)
    |> update_change(:canonical, &Synonyms.normalize/1)
    |> validate_required([:term, :canonical])
    |> validate_length(:term, min: 2, max: 80)
    |> validate_length(:canonical, min: 2, max: 80)
    |> unique_constraint(:term, message: "already exists")
  end
end
