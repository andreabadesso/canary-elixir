defmodule Edge.Words do
  @moduledoc """
  What a player reads when the service itself refuses a login. Refusals the world
  knows too are always in the world's own words, which clients recognize.
  """

  @words %{
    "en" => %{
      attempts: "Too many wrong passwords. Wait a few minutes and try again.",
      busy: "Many people are logging in right now. Try again in a few seconds.",
      database: "The server is coming back. Try again in a few seconds.",
      outdated: "The game was updated. Reload the page to go on."
    },
    "pt" => %{
      attempts: "Muitas tentativas com a senha errada. Espere alguns minutos e tente de novo.",
      busy: "Muita gente está entrando agora. Tente de novo em alguns segundos.",
      database: "O servidor está voltando. Tente de novo em alguns segundos.",
      outdated: "O jogo foi atualizado. Recarregue a página para continuar."
    }
  }

  def languages, do: Map.keys(@words)

  def say(what), do: @words |> Map.fetch!(Application.get_env(:canary_edge, :language, "en")) |> Map.fetch!(what)
end
