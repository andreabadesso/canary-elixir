defmodule Agents.UpgradeTest do
  use ExUnit.Case
  alias Agents.Upgrade.Package

  @release "releases/0.1.0"
  @app "lib/canary_agents-0.1.0/ebin"

  # A release as small as it can be: a module, a library, and what the service is told.
  defp release(root, name, changes \\ %{}) do
    root = Path.join(root, name)

    source =
      changes[:source] || "defmodule Tried do\n  def init(_), do: {:ok, %{a: 1}}\n  def answer, do: 1\nend\n"

    files = %{
      "#{@release}/canary_agents.rel" => "",
      "#{@release}/runtime.exs" => "root is #{root}",
      "#{@release}/sys.config" => "[{logger,[{level,info}]}].\n",
      "#{@release}/vm.args" => "",
      "#{@app}/canary_agents.app" => "{application,canary_agents,[{vsn,\"0.1.0\"},{modules,[]}]}.\n",
      "lib/other-1.0/ebin/other.beam" => "other",
      "erts-1/bin/beam.smp" => "machine"
    }

    for {file, text} <- Map.merge(files, Map.delete(changes, :source)) do
      file = Path.join(root, file)
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, text)
    end

    [{module, beam}] = Code.with_diagnostics(fn -> Code.compile_string(source) end) |> elem(0)
    File.write!("#{root}/#{@app}/#{module}.beam", beam)
    File.write!("#{root}/source.ex", source)
    Package.write_shapes(["#{root}/source.ex"], "#{root}/#{@release}/shapes")
    Package.read(root)
  end

  @tag :tmp_dir
  test "what can be loaded into a running service, and why the rest cannot", %{tmp_dir: root} do
    old = release(root, "old")
    refused = fn name, changes -> Package.obstacles(old, release(root, name, changes), []) end

    assert refused.("same", %{}) == []

    other = "defmodule Tried do\n  def init(_), do: {:ok, %{a: 1}}\n  def answer, do: 2\nend\n"
    new = release(root, "new", %{source: other})
    assert Package.obstacles(old, new, []) == []
    assert Package.changed(old, new) == [Tried]
    assert Package.obstacles(old, new, [Tried]) == ["Tried says which processes there are"]

    assert refused.("library", %{"lib/other-1.0/ebin/other.beam" => "newer"}) == ["other-1.0 differs"]
    assert refused.("more", %{"lib/more-1.0/ebin/more.beam" => "more"}) == ["more-1.0 differs"]
    assert refused.("machine", %{"erts-1/bin/beam.smp" => "newer"}) == ["erts-1 differs"]

    assert refused.("settings", %{"#{@release}/sys.config" => "[{logger,[{level,debug}]}].\n"}) == [
             "sys.config differs"
           ]

    assert refused.("file", %{"lib/canary_agents-0.1.0/priv/tactics.json" => "{}"}) == [
             "the files that come with it differ"
           ]

    assert Package.read(Path.join(root, "nowhere")) == nil
  end

  @tag :tmp_dir
  test "a process that keeps something else needs a way from the one to the other", %{tmp_dir: root} do
    old = release(root, "old")
    begin = "  def init(_), do: {:ok, %{a: 1, b: 2}}\n"
    without = release(root, "without", %{source: "defmodule Tried do\n#{begin}  def answer, do: 1\nend\n"})
    assert Package.obstacles(old, without, []) == ["Tried keeps something else"]

    source = "defmodule Tried do\n#{begin}  def migrate(state), do: Map.put(state, :b, 2)\nend\n"
    with_one = release(root, "with", %{source: source})
    assert Package.obstacles(old, with_one, []) == []
    assert Package.migrating(old, with_one) == [Tried]
    # That one was for the step before.
    third = release(root, "third", %{source: String.replace(source, "b: 2}", "b: 3}")})
    assert Package.obstacles(with_one, third, []) == ["Tried keeps something else"]
  end

  def noon, do: 12

  @tag :tmp_dir
  test "no process keeps a function that ends with its code", %{tmp_dir: directory} do
    FakeAtlas.share()
    start_supervised!({FakeAccounts, %{}})

    settings = [
      players: 2,
      # They sleep at night, whenever the tests run.
      hour: &__MODULE__.noon/0,
      site: true,
      model: [budget: 1.0],
      parties: [file: Path.join(directory, "parties.json")],
      mcp: [accounts: FakeAccounts]
    ]

    children = Agents.Application.children(Agents.Secret.new("k"), nil, FakeAccounts, settings)
    start_supervised!(%{id: :service, start: {Supervisor, :start_link, [children, [strategy: :rest_for_one]]}})
    world = start_supervised!({FakeWorld, []})

    Eventually.until("somebody at work", fn ->
      Enum.any?(["Zeca Trovao", "Luma Rasante"], &FakeWorld.body(world, &1))
    end)

    servers =
      for pid <- Process.list(),
          {:dictionary, known} <- [Process.info(pid, :dictionary)],
          {module, :init, 1} <- [known[:"$initial_call"]],
          String.starts_with?(inspect(module), "Agents."),
          do: {module, pid}

    # Were it none, this would prove nothing.
    assert MapSet.subset?(MapSet.new([Agents.Life, Agents.Link, Agents.Ledger]), MapSet.new(servers, &elem(&1, 0)))

    assert for({module, pid} <- servers, kept <- Agents.Upgrade.functions(:sys.get_state(pid)), do: {module, kept}) ==
             []
  end

  test "the key is not in what gets written down, but in what is sent" do
    key = Agents.Secret.new("hush")
    refute inspect(%{key: key}) =~ "hush"
    assert JSON.encode!(%{key: key}) == ~s({"key":"hush"})
    assert Agents.Secret.known?(key, "hush")
    refute Agents.Secret.known?(key, nil)
  end
end
