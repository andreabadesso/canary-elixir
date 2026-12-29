defmodule Agents.RouterTest do
  use ExUnit.Case, async: true

  # The world keeps its connection. When the body comes after the headers, a refusal must not
  # look for it a second time: it would take it from the next packet.
  test "a packet that is refused leaves the connection fit for the next one" do
    server =
      start_supervised!(
        {Bandit, plug: {Agents.Router, key: Agents.Secret.new("k")}, ip: :loopback, port: 0, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, nodelay: true])

    for {status, body} <- [{400, "{"}, {400, "[1, 2]"}, {403, ~s({"key": "other"})}, {400, "no packet"}, {403, "{}"}] do
      :ok = :gen_tcp.send(socket, "POST /bridge HTTP/1.1\r\nhost: here\r\ncontent-length: #{byte_size(body)}\r\n\r\n")
      Process.sleep(50)
      :ok = :gen_tcp.send(socket, body)
      assert {:ok, "HTTP/1.1 " <> <<answered::binary-size(3)>> <> _} = :gen_tcp.recv(socket, 0, 5_000)
      assert {body, answered} == {body, to_string(status)}
    end
  end
end
