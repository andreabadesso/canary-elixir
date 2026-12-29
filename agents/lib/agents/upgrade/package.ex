defmodule Agents.Upgrade.Package do
  @moduledoc """
  A built release on the disk, and what keeps the code of another from being loaded into
  a service that runs this one.
  """
  @app "canary_agents"
  @release ["runtime.exs", "sys.config", "vm.args", "env.sh"]

  defstruct [:root, :release, :ebin, :consolidated, :modules]

  @doc "What is in the directory of a release, or nil when it is none of this service."
  def read(root) do
    with [release] <- Path.wildcard("#{root}/releases/*/#{@app}.rel"),
         [app] <- Path.wildcard("#{root}/lib/#{@app}-*/ebin/#{@app}.app") do
      {ebin, release} = {Path.dirname(app), Path.dirname(release)}
      consolidated = Path.join(release, "consolidated")

      # The consolidated ones come first, as they do for the code server.
      modules =
        for directory <- [ebin, consolidated], file <- Path.wildcard("#{directory}/*.beam"), into: %{} do
          {:ok, {module, sum}} = :beam_lib.md5(to_charlist(file))
          {module, {sum, file}}
        end

      %__MODULE__{root: root, release: release, ebin: ebin, consolidated: consolidated, modules: modules}
    else
      _ -> nil
    end
  end

  @doc "The modules of the new one that the old one has otherwise or not at all."
  def changed(old, new) do
    for {module, {sum, _}} <- new.modules, not match?({^sum, _}, old.modules[module]), do: module
  end

  @doc """
  Why the new one needs a restart, in words, none when it does not. `supervisors` are the
  modules that say which processes there are: nobody asks them again.
  """
  def obstacles(old, new, supervisors) do
    changed = changed(old, new)

    others(old, new) ++
      for(file <- @release, text(old, file) != text(new, file), do: "#{file} differs") ++
      if(facts(old) != facts(new), do: ["the application is described otherwise"], else: []) ++
      if(files(old, "priv/**") != files(new, "priv/**"), do: ["the files that come with it differ"], else: []) ++
      for(module <- supervisors, module in changed, do: "#{inspect(module)} says which processes there are") ++
      shapes(shapes(old), shapes(new))
  end

  # The virtual machine and the libraries.
  defp others(old, new) do
    {before, now} = {libraries(old), libraries(new)}

    for name <- Enum.uniq(Map.keys(before) ++ Map.keys(now)), before[name] != now[name], uniq: true do
      "#{name |> Path.split() |> Enum.take(-3) |> hd()} differs"
    end
  end

  defp libraries(%{root: root}) do
    for pattern <- ["lib/*/ebin/*", "erts-*/bin/beam.smp"],
        file <- Path.wildcard("#{root}/#{pattern}"),
        not String.starts_with?(file, "#{root}/lib/#{@app}-"),
        into: %{},
        do: {Path.relative_to(file, root), sum(file)}
  end

  defp files(%{ebin: ebin}, pattern) do
    directory = Path.dirname(ebin)

    for file <- Path.wildcard("#{directory}/#{pattern}"),
        File.regular?(file),
        do: {Path.relative_to(file, directory), sum(file)}
  end

  # Of a module only the code counts: the rest may differ from one build to the next.
  defp sum(file) do
    with ".beam" <- Path.extname(file),
         {:ok, {_, sum}} <- :beam_lib.md5(to_charlist(file)),
         do: sum,
         else: (_ -> file |> File.read!() |> :erlang.md5())
  end

  # In the text of this one the keys stand in another order in every build.
  defp text(package, "sys.config" = file) do
    with {:ok, terms} <- :file.consult(~c"#{package.release}/#{file}"), do: terms
  end

  # Each knows where it lies itself.
  defp text(package, file) do
    case File.read(Path.join(package.release, file)) do
      {:ok, text} -> String.replace(text, package.root, "")
      _ -> nil
    end
  end

  defp facts(%{ebin: ebin}) do
    {:ok, [{:application, _, facts}]} = :file.consult(~c"#{ebin}/#{@app}.app")
    Keyword.drop(facts, [:modules, :vsn])
  end

  defp shapes(%{release: release}) do
    case File.read(Path.join(release, "shapes")) do
      {:ok, shapes} -> :erlang.binary_to_term(shapes)
      _ -> nil
    end
  end

  # What a process keeps was made by the old code. When the new one makes it otherwise, it
  # has to say how one becomes the other, in a `migrate/1` that was written for that. Of a
  # struct nobody knows who keeps one.
  defp shapes(nil, _), do: ["nobody wrote down what the processes keep"]
  defp shapes(_, nil), do: ["nobody wrote down what the processes keep"]

  defp shapes(old, new) do
    for {module, shape} <- new,
        known when known != nil <- [old[module]],
        shape.struct != known.struct or
          (shape.keeps != known.keeps and (shape.migrate == nil or shape.migrate == known.migrate)),
        do: "#{module} keeps something else"
  end

  @doc "The modules whose processes have to turn what they keep into what the new code expects."
  def migrating(old, new) do
    {old, new} = {shapes(old), shapes(new)}

    for {module, %{keeps: keeps, migrate: migrate}} <- new, migrate != nil, old[module], old[module].keeps != keeps do
      Module.concat([module])
    end
  end

  @doc """
  For the build: of each module in the sources, a sum of what its processes begin with, of
  the fields of its struct, and of its `migrate/1`.
  """
  def write_shapes(sources, file) do
    shapes =
      for source <- sources,
          {module, body} <- source |> File.read!() |> Code.string_to_quoted!() |> modules(""),
          into: %{} do
        {module, %{keeps: digest(body, [:init]), struct: digest(body, [:defstruct]), migrate: digest(body, [:migrate])}}
      end

    File.write!(file, :erlang.term_to_binary(shapes))
  end

  defp modules({:defmodule, _, [{:__aliases__, _, name}, [do: body]]}, outside) do
    name = Enum.join(List.wrap(if(outside != "", do: outside)) ++ name, ".")
    [{name, statements(body)} | body |> statements() |> Enum.flat_map(&modules(&1, name))]
  end

  defp modules({:__block__, _, statements}, outside), do: Enum.flat_map(statements, &modules(&1, outside))
  defp modules(_, _), do: []

  defp statements({:__block__, _, statements}), do: statements
  defp statements(statement), do: [statement]

  defp digest(body, wanted) do
    case Enum.filter(body, &(defines(&1) in wanted)) do
      [] ->
        nil

      found ->
        found |> Macro.prewalk(&Macro.update_meta(&1, fn _ -> [] end)) |> :erlang.term_to_binary() |> :erlang.md5()
    end
  end

  defp defines({:defstruct, _, _}), do: :defstruct
  defp defines({kind, _, [{:when, _, [head | _]} | _]}) when kind in [:def, :defp], do: defines({kind, [], [head]})
  defp defines({kind, _, [{name, _, _} | _]}) when kind in [:def, :defp], do: name
  defp defines(_), do: nil
end
