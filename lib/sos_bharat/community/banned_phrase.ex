defmodule SosBharat.Community.BannedPhrase do
  @moduledoc "A phrase that holds a job post for review (e.g. asking applicants for fees). §9.1"
  use SosBharat.Schema

  schema "banned_phrases" do
    field :phrase, :string
    field :note, :string
    timestamps()
  end

  def changeset(bp, attrs) do
    bp
    |> cast(attrs, [:phrase, :note])
    |> update_change(:phrase, &String.trim/1)
    |> validate_required([:phrase])
    |> validate_length(:phrase, min: 3, max: 100)
    |> validate_length(:note, max: 200)
    |> unique_constraint(:phrase,
      name: :banned_phrases_phrase_index,
      message: "is already in the list"
    )
  end
end
