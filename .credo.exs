# Credo configuration. Defaults, with two design limits relaxed: Ecto transactions and
# `with`/`case` pipelines in the contexts nest one level deeper than Credo's default, and the
# v2 import mapper is a long but flat list of field conversions.
%{
  configs: [
    %{
      name: "default",
      files: %{
        included: ["lib/", "test/", "config/", "priv/repo/"],
        excluded: [~r"/_build/", ~r"/deps/"]
      },
      strict: false,
      checks: %{
        extra: [
          {Credo.Check.Refactor.Nesting, [max_nesting: 4]},
          {Credo.Check.Refactor.CyclomaticComplexity, [max_complexity: 16]},
          {Credo.Check.Warning.MissedMetadataKeyInLoggerConfig,
           [metadata_keys: [:request_id, :user_id]]}
        ]
      }
    }
  ]
}
