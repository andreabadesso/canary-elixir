defmodule Agents.Players do
  @moduledoc "The synthetic players: for each of the cast a body and a life, which live and fall together."
  use Supervisor
  alias Agents.{Body, Cast, Clock, Life}

  def start_link(options), do: Supervisor.start_link(__MODULE__, options, name: __MODULE__)

  # All of them are here, not only those who play: somebody the last configuration left in
  # the world has to go home.
  @impl true
  def init(options) do
    {count, options} = Keyword.pop!(options, :count)
    options = Keyword.put_new(options, :hour, &Clock.hour/0)

    children =
      for {persona, place} <- Enum.with_index(Cast.all()) do
        life = [persona: persona, place: place, plays: place < count] ++ options
        both = [{Body, name: persona.name}, {Life, life}]

        %{
          id: persona.name,
          type: :supervisor,
          start: {Supervisor, :start_link, [both, [strategy: :one_for_all, max_restarts: 30, max_seconds: 60]]}
        }
      end

    Supervisor.init(children, strategy: :one_for_one, max_restarts: 30, max_seconds: 60)
  end
end
