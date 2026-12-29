# Writes the orders the brain gives now into the recorded hunts, after a change that was
# meant to alter them, such as new formulas of the spells:
#   MIX_ENV=test mix run --no-start test/hunting/record.exs [file to write]
# It says what changed; read that before keeping the file.
Code.require_file("recording.exs", __DIR__)
alias Agents.Hunting.{Brain, Recording}

plain = fn order ->
  Map.new(order, fn
    {:path, path} -> {:path, Enum.map(path, &Tuple.to_list/1)}
    {:at, at} -> {:at, Tuple.to_list(at)}
    other -> other
  end)
end

kind = fn order -> Enum.join([order.do, order[:words] || order[:item]] |> Enum.reject(&is_nil/1), " ") end

{hunts, changes} =
  Recording.hunts()
  |> Task.async_stream(
    fn hunt ->
      {scenes, {_, changes}} =
        Enum.map_reduce(hunt["scenes"], {Recording.brain(hunt), []}, fn given, {brain, changes} ->
          brain = %{brain | retreat: if(given["retreat"], do: given["now"] + 1)}
          {orders, brain} = Brain.think(brain, Recording.scene(given), given["news"])
          before = Enum.map(given["orders"], &Recording.order/1)
          gone = for order <- before -- orders, do: "- " <> kind.(order)
          new = for order <- orders -- before, do: "+ " <> kind.(order)
          {%{given | "orders" => Enum.map(orders, plain), "mood" => "#{brain.mood}"}, {brain, changes ++ gone ++ new}}
        end)

      {%{hunt | "scenes" => scenes}, changes}
    end,
    timeout: :infinity
  )
  |> Enum.map(fn {:ok, hunt} -> hunt end)
  |> Enum.unzip()

changes
|> List.flatten()
|> Enum.frequencies()
|> Enum.sort_by(&(-elem(&1, 1)))
|> Enum.each(fn {what, count} -> IO.puts("#{count} #{what}") end)

file = List.first(System.argv()) || Recording.path()
File.write!(file, hunts |> JSON.encode!() |> :zlib.gzip())
IO.puts("written to #{file}")
