defmodule Edge.SessionsTest do
  use ExUnit.Case, async: true
  alias Edge.Sessions

  defp server(options), do: start_supervised!(%{id: make_ref(), start: {GenServer, :start_link, [Sessions, options]}})
  defp use_session(server, id), do: GenServer.call(server, {:use, id})

  test "a session lives while somebody uses it, and a while more" do
    server = server(idle: 40)
    :ok = GenServer.call(server, {:new, "s", 7, "p"})
    player = spawn(fn -> use_session(server, "s") && Process.sleep(:infinity) end)
    Process.sleep(80)
    assert {:ok, 7, "p"} = use_session(server, "s") |> tap(fn _ -> :ok end)
    Process.exit(player, :kill)
  end

  test "a session nobody uses ends" do
    server = server(idle: 20)
    :ok = GenServer.call(server, {:new, "s", 7, "p"})
    Process.sleep(40)
    assert use_session(server, "s") == :unknown
    assert use_session(server, "other") == :unknown
  end

  test "an account keeps the newest sessions, and the ones in use" do
    server = server([])
    :ok = GenServer.call(server, {:new, "0", 7, "p"})
    {:ok, 7, "p"} = use_session(server, "0")
    for n <- 1..7, do: GenServer.call(server, {:new, "#{n}", 7, "p"}) && Process.sleep(2)
    known = for n <- 0..7, use_session(server, "#{n}") != :unknown, do: n
    assert known == [0, 3, 4, 5, 6, 7]
  end

  test "sessions and tickets have one length and are never the same" do
    assert byte_size(Sessions.random()) == 43
    assert Sessions.random() != Sessions.random()
  end
end
