defmodule Agents.MixProject do
  use Mix.Project

  def project do
    [
      app: :canary_agents,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_options: [warnings_as_errors: true],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: [canary_agents: [include_executables_for: [:unix], steps: [:assemble, &shapes/1]]]
    ]
  end

  # For loading one build into a service that runs another, see Agents.Upgrade.
  defp shapes(release) do
    Agents.Upgrade.Package.write_shapes(Path.wildcard("lib/**/*.ex"), Path.join(release.version_path, "shapes"))
    release
  end

  # The tests start what they need, against a world and a gateway of their own.
  def application do
    [extra_applications: [:logger, :crypto]] ++
      if(Mix.env() == :test, do: [], else: [mod: {Agents.Application, []}])
  end

  defp deps do
    [
      {:bandit, "~> 1.6"},
      {:finch, "~> 0.19"},
      {:myxql, "~> 0.7"}
    ]
  end
end
