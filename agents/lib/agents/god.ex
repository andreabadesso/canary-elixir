defmodule Agents.God do
  @moduledoc """
  Orders of the server's owner: teleport, heal, give, tell, profile. They come in through a
  unix socket that only root and this service can open, never through a port, so neither the
  site nor the MCP endpoint can reach them. The same words as with the gateway, see
  scripts/god.sh.
  """
  @behaviour Plug
  require Logger
  alias Agents.{Guide, Link, Posted, Sage}
  alias Agents.Mcp.Text
  alias Atlas.Lore

  @usage "usage: teleport <player> <player | place | x,y,z> · heal <player> · give <player> <item> [count] · say <text> · profile [seconds]"
  @somewhere {32_369, 32_241, 7}
  # How often a profile looks at who is working.
  @sample 10

  def child_spec(path), do: %{id: __MODULE__, start: {__MODULE__, :start_link, [path]}, type: :supervisor}

  @doc "Opens the socket."
  def start_link(path) do
    # Left behind by the previous process.
    File.rm(path)

    with {:ok, server} <- Bandit.start_link(plug: __MODULE__, ip: {:local, path}, port: 0, startup_log: false) do
      File.chmod!(path, 0o600)
      {:ok, server}
    end
  end

  @impl true
  def init(options), do: options

  @impl true
  def call(conn, _) do
    {answer, conn} =
      with {:ok, body, conn} <- Posted.read(conn, 65_536) do
        case JSON.decode(body) do
          {:ok, [_ | _] = words} -> {words |> Enum.map(&to_string/1) |> obey(), conn}
          _ -> {{:error, @usage}, conn}
        end
      else
        {_, conn} -> {{:error, "not an order"}, conn}
      end

    {status, answer} =
      case answer do
        {:ok, done} -> {200, [ok: true, done: done]}
        {:error, reason} -> {400, [ok: false, error: to_string(reason)]}
      end

    conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Text.encode(answer))
  end

  defp obey(words) do
    with {:ok, _} = done <- order(words) do
      Logger.info("[god] #{Enum.join(words, " ")}")
      done
    end
  end

  @doc "What the owner says, word by word: `{:ok, answer}` or `{:error, reason}`."
  def order(["say" | [_ | _] = words]), do: Link.order("broadcast", %{text: Enum.join(words, " ")})
  def order(["profile" | rest]), do: {:ok, rest |> List.first("10") |> seconds() |> profile()}
  def order([_]), do: {:error, @usage}
  def order(["heal", player | _]), do: Link.order("heal", %{player: player})

  def order([verb, player | rest]) do
    words = rest |> Enum.join(" ") |> String.trim()

    cond do
      verb == "teleport" and words != "" -> teleport(player, words)
      verb == "give" and words != "" -> give(player, words)
      true -> {:error, "cannot do \"#{verb}\" like that"}
    end
  end

  def order(_), do: {:error, @usage}

  defp teleport(player, words) do
    case Regex.run(~r/\A(\d+)[\s,]+(\d+)[\s,]+(\d+)\z/, words) do
      [_ | numbers] ->
        [x, y, z] = Enum.map(numbers, &String.to_integer/1)
        Link.order("teleport", %{player: player, x: x, y: y, z: z})

      nil ->
        # Somebody of that name comes first, then a place.
        with {:error, _} = nobody <- Link.order("teleport", %{player: player, toPlayer: words}) do
          case Sage.locate(words, @somewhere) do
            nil -> nobody
            place -> arrive(player, place)
          end
        end
    end
  end

  defp arrive(player, %{at: {x, y, z}} = place) do
    with {:ok, there} <- Link.order("teleport", %{player: player, x: x, y: y, z: z}) do
      there = if is_map(there), do: there, else: %{}
      about = if place.about, do: true
      {:ok, Map.to_list(there) ++ [{"place", place.name}, {"about", about}]}
    end
  end

  defp give(player, words) do
    [_, name | count] = Regex.run(~r/\A(.*?)(?:\s+(\d+))?\z/s, words)
    count = count |> List.first("1") |> String.to_integer()
    lore = Atlas.shared().lore
    small = String.downcase(name)
    item = name |> Guide.item_ids() |> Enum.find(&(String.downcase(Lore.item_name(lore, &1)) == small))

    cond do
      item == nil -> {:error, "no item is called \"#{name}\""}
      count not in 1..10_000 -> {:error, "between 1 and 10000 at a time"}
      true -> Link.order("give", %{player: player, item: item, count: count})
    end
  end

  # ---- where the time goes

  defp seconds(text) do
    case Integer.parse(text) do
      {seconds, _} when seconds != 0 -> seconds |> max(1) |> min(60)
      _ -> 10
    end
  end

  # The work of each process, and what the working ones were seen doing. It goes on serving.
  defp profile(seconds) do
    before = work()
    {cpu, _} = :erlang.statistics(:runtime)
    seen = watch(System.monotonic_time(:millisecond) + seconds * 1000, %{})
    {now, _} = :erlang.statistics(:runtime)

    work = for {pid, {name, done}} <- work(), {_, earlier} = Map.get(before, pid, {name, 0}), do: {name, done - earlier}
    all = work |> Enum.sum_by(&elem(&1, 1)) |> max(1)
    looks = seen |> Map.values() |> Enum.sum() |> max(1)

    [
      seconds: seconds,
      cpuPercent: Float.round((now - cpu) / seconds / 10, 1),
      memoryMb: div(:erlang.memory(:total), 1_048_576),
      processes: work |> Enum.group_by(&elem(&1, 0), &elem(&1, 1)) |> Enum.map(&sum/1) |> shares(all),
      functions: shares(Map.to_list(seen), looks)
    ]
  end

  defp sum({name, parts}), do: {name, Enum.sum(parts)}

  defp shares(counts, all) do
    for {name, count} <- counts |> Enum.sort_by(&(-elem(&1, 1))) |> Enum.take(25),
        count > 0,
        do: {name, "#{Float.round(100 * count / all, 1)}%"}
  end

  defp watch(until, seen) do
    if System.monotonic_time(:millisecond) >= until do
      seen
    else
      Process.sleep(@sample)

      for(
        pid <- Process.list(),
        pid != self(),
        {:status, status} when status in [:running, :runnable, :garbage_collecting] <- [Process.info(pid, :status)],
        {:current_function, {module, name, arity}} <- [Process.info(pid, :current_function)],
        do: Exception.format_mfa(module, name, arity)
      )
      |> Enum.reduce(seen, fn name, seen -> Map.update(seen, name, 1, &(&1 + 1)) end)
      |> then(&watch(until, &1))
    end
  end

  defp work do
    for pid <- Process.list(), {:reductions, done} <- [Process.info(pid, :reductions)], into: %{} do
      {pid, {title(pid), done}}
    end
  end

  # Whoever plays a character goes by its name.
  defp title(pid) do
    with {:registered_name, name} when is_atom(name) <- Process.info(pid, :registered_name) do
      inspect(name)
    else
      _ ->
        case Registry.keys(Agents.Names, pid) do
          [name | _] when is_binary(name) -> name
          _ -> pid |> :proc_lib.translate_initial_call() |> then(fn {m, f, a} -> Exception.format_mfa(m, f, a) end)
        end
    end
  end
end
