defmodule Edge.LoginSocket do
  @moduledoc "One request for the character list, answered as the world would."
  @behaviour WebSock
  require Logger
  alias Edge.{Accounts, Attempts, Passwords, Sessions, Wire, Words, World}

  @impl true
  def init(address), do: {:ok, %{address: address, heard: ""}}

  @impl true
  def handle_in({data, opcode: :binary}, state) do
    heard = state.heard <> data

    case Wire.read_login(heard) do
      {:ok, request} -> {:stop, :normal, 1000, {:binary, answer(request, state.address)}, %{state | heard: ""}}
      {:outdated, key} -> {:stop, :normal, 1000, {:binary, refuse(key, Words.say(:outdated))}, %{state | heard: ""}}
      :more -> {:ok, %{state | heard: heard}}
      :error -> {:stop, :normal, 1002, %{state | heard: ""}}
    end
  end

  def handle_in(_, state), do: {:stop, :normal, 1003, state}

  @impl true
  def handle_info(_, state), do: {:ok, state}

  @impl true
  def terminate(_, _), do: :ok

  defp answer(%{key: key} = request, address) do
    case enter(request, address) do
      {:ok, list} -> Wire.characters(key, list)
      # The first five are the world's own words, which the page knows.
      {:error, text} -> refuse(key, text)
    end
  end

  defp refuse(key, text), do: Wire.refusal(key, Wire.latin1(text))

  defp enter(%{account: ""}, _), do: {:error, "Invalid email."}
  defp enter(%{password: ""}, _), do: {:error, "Invalid password."}

  defp enter(%{account: account, password: password}, address) do
    email = account |> Wire.from_latin1() |> String.downcase()

    with :up <- World.state(),
         {:allowed, true} <- {:allowed, Attempts.allowed?(address, email)},
         {:ok, found} <- check(email, password) do
      Attempts.right(address, email)
      {:ok, list(found)}
    else
      :away ->
        {:error, "Gameworld is starting up. Please wait."}

      {:allowed, false} ->
        Logger.warning("too many wrong passwords from #{:inet.ntoa(whole(address))}")
        {:error, Words.say(:attempts)}

      :busy ->
        {:error, Words.say(:busy)}

      :wrong ->
        Attempts.wrong(address, email)
        {:error, "Email or password is not correct."}
    end
  rescue
    error in [DBConnection.ConnectionError, MyXQL.Error] ->
      Logger.error("login without the database: #{error |> Exception.message() |> String.split("\n") |> hd()}")
      {:error, Words.say(:database)}
  end

  defp check(email, password) do
    account = Accounts.find(email)

    case if(account, do: Passwords.check(password, account.password), else: Passwords.pretend(password)) do
      {:ok, true} when account != nil -> {:ok, account}
      {:ok, _} -> :wrong
      :busy -> :busy
    end
  end

  defp list(account) do
    motd = Application.fetch_env!(:canary_edge, :motd)

    %{
      motd: if(motd != "", do: Wire.latin1("#{Accounts.motd_number()}\n#{motd}")),
      session: Sessions.new(account.id, account.password),
      world: Wire.latin1(Application.fetch_env!(:canary_edge, :world_name)),
      # Not where the world is, but what the page turns into /ws/7372.
      host: "127.0.0.1",
      port: 7372,
      names: Enum.map(Accounts.characters(account.id), &Wire.latin1/1)
    }
  end

  defp whole({a, b, c, d}) when a > 255 or b > 255 or c > 255 or d > 255, do: {a, b, c, d, 0, 0, 0, 0}
  defp whole(address), do: address
end
