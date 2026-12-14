[
  import_deps: [:ecto, :ecto_sql, :phoenix],
  # StreamData's `check all` and `gen all`. It's a test-only dependency, and import_deps
  # needs one in dev, where `mix format` runs.
  locals_without_parens: [all: :*],
  subdirectories: ["priv/*/migrations"],
  plugins: [Phoenix.LiveView.HTMLFormatter],
  # <.a> is inline, as <a> is, so the formatter never puts a link's text on its own lines;
  # that would underline a space after it. "link" and "button" are the defaults.
  inline_matcher: ["link", "button", ~r/^\.a$/],
  inputs: ["*.{heex,ex,exs}", "{config,credo,lib,test}/**/*.{heex,ex,exs}", "priv/*/seeds.exs"]
]
