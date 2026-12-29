defmodule Agents.Hunting.Grounds do
  @moduledoc "Turns places of the real map into something the brain can use."
  alias Agents.Hunting.{Breed, Ground}
  alias Atlas.Lore
  import Ground, only: [gap: 2, index: 2]

  @doc "What the brain knows about a monster, or nil for one that nobody hunts."
  def breed(name) do
    case Lore.monster(Atlas.shared().lore, name) do
      %{hostile: true} = monster -> Breed.of(monster, monster.attacks)
      _ -> nil
    end
  end

  @doc "The floor around a place and the dens on it: `{ground, dens}`."
  def around({_, _, _} = at, radius), do: {Ground.of(Atlas.shared(), at, radius), dens(at, radius)}

  @doc """
  A hunt around a place, without leaving its floor: `%{ground: _, dens: _, at: _, radius:
  _}`, with the dens that can be walked to, the closest first.
  """
  def survey({x, y, _} = at, radius) do
    ground = Ground.of(Atlas.shared(), at, radius + 12)
    inside = Ground.field(ground, {x, y})

    dens =
      dens(at, radius)
      |> Enum.filter(&(Ground.at(inside, index(ground, &1.at)) < Ground.far()))
      |> Enum.sort_by(&{gap(&1.at, {x, y}), &1.at})

    %{ground: ground, dens: dens, at: at, radius: radius}
  end

  defp dens(at, radius) do
    for {name, {x, y, _}} <- Atlas.spawns_near(Atlas.shared(), at, radius),
        breed(name) != nil,
        do: %{at: {x, y}, name: name}
  end
end
