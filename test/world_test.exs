defmodule Edge.WorldTest do
  use ExUnit.Case, async: true
  alias Edge.World

  defp listen(port \\ 0) do
    {:ok, socket} = :gen_tcp.listen(port, [:binary, ip: {127, 0, 0, 1}, reuseaddr: true, active: false])
    {:ok, port} = :inet.port(socket)
    {socket, port}
  end

  test "tells when the world goes away and when it is back" do
    {socket, port} = listen()
    world = start_supervised!({World, port: port, name: :some_world})
    assert World.state(world) == :up

    # Somebody is sent home a moment before the port closes.
    assert World.look(world) == :up
    waiting = Task.async(fn -> World.wait(:away, 3000, world) end)
    :gen_tcp.close(socket)
    assert Task.await(waiting) == :away
    assert World.look(world) == :away

    waiting = Task.async(fn -> World.wait(:up, 3000, world) end)
    {_, ^port} = listen(port)
    assert Task.await(waiting) == :up
  end

  test "does not wait for ever" do
    {_, port} = listen()
    world = start_supervised!({World, port: port, name: :steady_world})
    assert World.wait(:away, 30, world) == :up
  end
end
