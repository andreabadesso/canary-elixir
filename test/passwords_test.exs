defmodule Edge.PasswordsTest do
  use ExUnit.Case, async: false
  alias Edge.Passwords

  # As the world stores it: without the parameters.
  defp stored(password, parallelism \\ 2) do
    password
    |> Argon2.hash_pwd_salt(t_cost: 2, m_cost: 16, parallelism: parallelism)
    |> String.replace_prefix("$argon2id$v=19$m=65536,t=2,p=#{parallelism}", "")
  end

  test "knows the ways a password is stored" do
    assert Passwords.right?("a-test-password", stored("a-test-password"))
    refute Passwords.right?("A-test-password", stored("a-test-password"))
    assert Passwords.right?("god", "21298df8a3277357ee55b01df9530b535cf08ec1")
    refute Passwords.right?("dog", "21298df8a3277357ee55b01df9530b535cf08ec1")
    refute Passwords.right?("locked", "locked")
    refute Passwords.right?("", "")
  end

  test "uses the parameters of the world it stands in front of" do
    refute Passwords.right?("a-test-password", stored("a-test-password", 1))
    Application.put_env(:canary_edge, :argon2, "m=65536,t=2,p=1")
    assert Passwords.right?("a-test-password", stored("a-test-password", 1))
  after
    Application.delete_env(:canary_edge, :argon2)
  end

  test "stores a new password as the world would" do
    {:ok, server} = Passwords.start_link(name: :new_passwords)

    for parameters <- ["m=65536,t=2,p=2", "m=65536,t=2,p=1"] do
      Application.put_env(:canary_edge, :argon2, parameters)
      assert {:ok, "$" <> _ = stored} = Passwords.store("a-new-password", server)
      assert [_, _, _] = String.split(stored, "$")
      assert Passwords.right?("a-new-password", stored)
      refute Passwords.right?("another-password", stored)
    end
  after
    Application.delete_env(:canary_edge, :argon2)
  end

  test "an answer that cannot be is not an accident" do
    {:ok, server} = Passwords.start_link(name: :broken_passwords)
    assert {:ok, false} = Passwords.pretend("whatever", server)
    assert Passwords.check("x", "$not$base64!", server) in [:busy, {:ok, false}]
    assert {:ok, false} = Passwords.pretend("still answers", server)
  end

  test "checks one at a time, in order, and refuses a long line" do
    {:ok, server} = Passwords.start_link(name: :slow_passwords, at_once: 1)
    test = self()

    work = fn n ->
      fn ->
        send(test, {:start, n})
        receive do: (:go -> :ok), after: (20 -> :ok)
        send(test, {:stop, n})
        true
      end
    end

    asked = for n <- 1..25, do: Task.async(fn -> Process.sleep(n * 2) && GenServer.call(server, {:check, work.(n)}) end)
    answers = Task.await_many(asked)
    assert Enum.count(answers, &(&1 == {:ok, true})) >= 21
    assert :busy in answers

    order = for _ <- 1..Enum.count(answers, &(&1 == {:ok, true})), do: {next(), next()}
    assert Enum.all?(order, fn {{:start, a}, {:stop, b}} -> a == b end)
  end

  defp next do
    receive do
      message -> message
    after
      1000 -> flunk("nothing more happened")
    end
  end
end
