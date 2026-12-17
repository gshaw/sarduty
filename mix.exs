defmodule App.MixProject do
  use Mix.Project

  def project do
    [
      app: :sarduty,
      version: "0.2.0",
      elixir: "~> 1.20",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {App.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:bandit, "~> 1.0"},
      {:cloak, "~> 1.1"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ecto_sql, "~> 3.12"},
      {:eqrcode, "~> 0.3.0"},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      # Only App.SQLiteCopy reads SQLite. Both go after the move (#109).
      {:exqlite, "~> 0.42"},
      {:floki, ">= 0.30.0"},
      {:gettext, "~> 1.0"},
      {:honeybadger, "~> 0.24"},
      {:image, "~> 1.3"},
      {:jason, "~> 1.2"},
      {:oban, "~> 2.19"},
      {:ex_fuzz, "~> 0.2.2", only: :test},
      {:lazy_html, ">= 0.0.0", only: :test},
      {:mdex, "~> 0.13"},
      {:phoenix_ecto, "~> 4.4"},
      {:phoenix_html, "~> 4.0"},
      {:phoenix_live_reload, "~> 1.6", only: :dev},
      {:phoenix_live_view, "~> 1.1"},
      {:phoenix, "~> 1.8"},
      {:postgrex, "~> 0.20"},
      {:req, "~> 0.5"},
      {:stream_data, "~> 1.0", only: :test},
      {:swoosh, "~> 1.20"},
      {:tailwind, "~> 0.4", runtime: Mix.env() == :dev},
      {:tzdata, "~> 1.1"},
      {:wax_, "~> 0.7"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      # The checks live in .mise.toml; this keeps the Phoenix-standard name working.
      precommit: "cmd mise run ci",
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      # App.SampleRepo migrates itself at boot, but its database has to exist.
      "ecto.create": ["ecto.create -r App.Repo -r App.SampleRepo"],
      "ecto.drop": ["ecto.drop -r App.Repo -r App.SampleRepo"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create -r App.Repo -r App.SampleRepo --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["compile", "tailwind default", "esbuild default"],
      "assets.deploy": ["tailwind default --minify", "esbuild default --minify", "phx.digest"]
    ]
  end
end
