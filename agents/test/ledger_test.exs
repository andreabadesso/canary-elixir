defmodule Agents.LedgerTest do
  use ExUnit.Case
  import Eventually
  import ExUnit.CaptureLog
  alias Agents.Ledger

  @moduletag :tmp_dir

  defp ledger(options),
    do: start_supervised!({Ledger, Keyword.merge([budget: 1, key: true, today: fn -> "2026-03-01" end], options)})

  defp day(directory, text) do
    file = Path.join(directory, "players.json")
    File.write!(file, text)
    file
  end

  test "goes on with the day of the gateway and writes it down in its words", %{tmp_dir: directory} do
    file = day(directory, ~s({"day":"2026-03-01","cost":0.25,"calls":7}))
    ledger(file: file)
    assert Ledger.usage() == %{day: "2026-03-01", cost: 0.25, calls: 7, budget: 1, thinking: true}
    :ok = Ledger.settle(Ledger.turn(), true, 0.5)
    assert JSON.decode!(File.read!(file)) == %{"day" => "2026-03-01", "cost" => 0.75, "calls" => 8}
  end

  test "another day has a budget of its own", %{tmp_dir: directory} do
    ledger(file: day(directory, ~s({"day":"2026-02-28","cost":1,"calls":7})))
    assert %{day: "2026-03-01", cost: 0, calls: 0} = Ledger.usage()
    assert Ledger.turn()
  end

  test "a file that nobody can read is no second budget", %{tmp_dir: directory} do
    file = day(directory, ~s({"day":"2026-0))
    assert capture_log(fn -> ledger(file: file) end) =~ "unreadable"
    assert Ledger.turn() == nil
  end

  test "the last fifth is for people, and what is on its way counts" do
    ledger([])
    :ok = Ledger.settle(Ledger.turn(), true, 0.7985)
    assert Ledger.turn(false) == nil
    turn = Ledger.turn(true)
    :ok = Ledger.settle(turn, true, 0.198)
    first = Ledger.turn()
    assert first
    assert Ledger.turn() == nil
    :ok = Ledger.settle(first, true, 0.002)
    assert Ledger.turn() == nil
  end

  test "three at once, and nobody without a key" do
    ledger([])
    turns = for _ <- 1..3, do: Ledger.turn()
    assert Enum.all?(turns) and Ledger.turn() == nil
    Ledger.settle(hd(turns), true, 0)
    assert Ledger.turn()
    stop_supervised!(Ledger)
    ledger(key: false)
    assert Ledger.turn() == nil and not Ledger.usage().thinking
  end

  test "four failures in a row are a pause" do
    ledger([])
    for answered? <- [false, false, false, true, false, false, false], do: Ledger.settle(Ledger.turn(), answered?, 0)
    turn = Ledger.turn()
    assert turn
    Ledger.settle(turn, false, 0)
    assert Ledger.turn() == nil
  end

  test "whoever dies in the middle has paid, and so has whoever is cut off by the end", %{tmp_dir: directory} do
    file = Path.join(directory, "players.json")
    ledger(file: file)
    {pid, ref} = spawn_monitor(fn -> Ledger.turn() end)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}
    until("the charge", fn -> Ledger.usage().calls == 1 end)
    assert Ledger.usage().cost == 0.0005
    assert Ledger.turn()
    stop_supervised!(Ledger)
    assert %{"cost" => 0.001, "calls" => 2} = JSON.decode!(File.read!(file))
  end
end
