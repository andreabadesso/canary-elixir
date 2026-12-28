defmodule Edge.WordsTest do
  use ExUnit.Case, async: false
  alias Edge.{Wire, Words}

  test "every language says everything, in letters the client can show" do
    for language <- Words.languages(), what <- [:attempts, :busy, :database] do
      Application.put_env(:canary_edge, :language, language)
      said = Words.say(what)
      assert said |> Wire.latin1() |> Wire.from_latin1() == said
    end
  after
    Application.delete_env(:canary_edge, :language)
  end
end
