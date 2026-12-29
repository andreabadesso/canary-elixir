defmodule Edge.AttemptsTest do
  use ExUnit.Case, async: true
  alias Edge.Attempts

  @minute 60_000
  setup_all do: start_supervised!(Attempts) && :ok

  test "an address stops after fifteen wrong passwords, and goes on minutes later" do
    here = {10, 0, 0, 1}
    for n <- 1..14, do: Attempts.wrong(here, "who#{n}", 0)
    assert Attempts.allowed?(here, "me", 0)
    Attempts.wrong(here, "who15", 0)
    refute Attempts.allowed?(here, "me", 0)
    refute Attempts.allowed?(here, "me", 4 * @minute)
    assert Attempts.allowed?({10, 0, 0, 2}, "me", 0)
    assert Attempts.allowed?(here, "me", 6 * @minute)
  end

  test "an account guessed from many addresses closes to strangers, not to its owner" do
    Attempts.right({10, 1, 0, 1}, "owner", 0)
    for n <- 1..30, do: Attempts.wrong({10, 2, 0, n}, "owner", 0)
    refute Attempts.allowed?({10, 3, 0, 1}, "owner", 0)
    assert Attempts.allowed?({10, 1, 0, 1}, "owner", 0)
    assert Attempts.allowed?({10, 3, 0, 1}, "another", 0)
  end

  test "whoever comes with one name has twelve turns in ten minutes, right or wrong" do
    for _ <- 1..12, do: assert(Attempts.turn?({"login", "me"}, 0))
    refute Attempts.turn?({"login", "me"}, 0)
    refute Attempts.turn?({"login", "me"}, 9 * @minute)
    assert Attempts.turn?({"login", "you"}, 0)
    assert Attempts.turn?({"register", "me"}, 0)
    assert Attempts.turn?({"login", "me"}, 11 * @minute)
  end
end
