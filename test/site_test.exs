defmodule Edge.SiteTest do
  @moduledoc "What is refused before anybody asks the database; the rest is in agents/e2e/site.ts."
  use ExUnit.Case, async: false

  setup do
    start_supervised!(Edge.Attempts)
    %{port: door(site: true)}
  end

  defp door(options) do
    server =
      start_supervised!({Bandit, plug: {Edge.Router, options}, ip: :loopback, port: 0, startup_log: false}, id: options)

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    port
  end

  defp connect(port) do
    {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false, nodelay: true])
    socket
  end

  # The body on its own, as it may arrive.
  defp post(socket, path, body, kind \\ "application/json") do
    :ok =
      :gen_tcp.send(
        socket,
        "POST #{path} HTTP/1.1\r\nhost: here\r\ncontent-type: #{kind}\r\ncontent-length: #{byte_size(body)}\r\n\r\n"
      )

    Process.sleep(20)
    :ok = :gen_tcp.send(socket, body)
    {:ok, answer} = :gen_tcp.recv(socket, 0, 5_000)
    ["HTTP/1.1 " <> <<status::binary-size(3)>> <> _, said] = String.split(answer, "\r\n\r\n", parts: 2)
    {String.to_integer(status), with({:ok, %{"error" => why}} <- JSON.decode(said), do: why, else: (_ -> said))}
  end

  test "says what is wrong with a new account, all on one connection", %{port: port} do
    socket = connect(port)
    name = "o login precisa ter de 3 a 24 letras ou números"
    length = "a senha precisa ter de 8 a 64 caracteres"

    register = fn login, password ->
      post(socket, "/api/register", JSON.encode!(%{login: login, password: password}))
    end

    for login <- ["ab", "a b c", "ação", String.duplicate("a", 25), "me@agents", "abc\n", "", 7, nil],
        do: assert({login, register.(login, "long-enough")} == {login, {400, name}})

    for password <- ["", "seven77", String.duplicate("x", 65), 12_345_678, nil],
        do: assert({password, register.("somebody", password)} == {password, {400, length}})

    # Counted as a browser counts: four of these are eight.
    assert {400, ^length} = register.("somebody", "🐀🐀🐀")
    assert {400, "invalid JSON"} = post(socket, "/api/register", "{")
    assert {400, ^name} = post(socket, "/api/register", "[1]")
  end

  test "answers nothing but what a page of its own sends", %{port: port} do
    assert {404, "not found"} = post(connect(port), "/api/login", "{}", "text/plain")
    assert {404, "not found"} = post(connect(port), "/api/characters", "{}")
    assert {413, "too large"} = post(connect(port), "/api/login", String.duplicate(" ", 70_000))
  end

  test "is not there unless it was asked for" do
    assert {404, "not found"} = post(connect(door([])), "/api/login", "{}")
  end

  test "twelve attempts with a name in ten minutes, however it is written", %{port: port} do
    socket = connect(port)
    register = fn login -> post(socket, "/api/register", JSON.encode!(%{login: login, password: "x"})) end
    for n <- 1..12, do: assert({400, "a senha" <> _} = register.(if rem(n, 2) == 0, do: "guessed", else: "GUESSED"))
    assert {400, "muitas tentativas: espere alguns minutos"} = register.("guessed")
    assert {400, "a senha" <> _} = register.("another")
  end
end
