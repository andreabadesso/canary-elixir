defmodule CanaryEdge.MixProject do
  use Mix.Project

  def project do
    [
      app: :canary_edge,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_options: [warnings_as_errors: true],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [canary_edge: [include_executables_for: [:unix]]]
    ]
  end

  # The tests bring their own accounts and worlds, and start what they need.
  def application do
    [extra_applications: [:logger, :crypto, :public_key]] ++
      if(Mix.env() == :test, do: [], else: [mod: {Edge.Application, []}])
  end

  defp deps do
    [
      {:bandit, "~> 1.6"},
      {:websock_adapter, "~> 0.5"},
      {:myxql, "~> 0.7"},
      {:argon2_elixir, "~> 4.1"}
    ]
  end
end
