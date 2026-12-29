defmodule Agents.Hunting.Params do
  @moduledoc """
  The knobs of the hunting brain. Training moves them, live trials judge them and the
  strategist may ask for changes, always inside these limits.
  """

  # {name, start, least, most, whole?, what it is about}
  @knobs [
    {:lure, 2, 1, 8, true, "monsters gathered before the attack starts"},
    {:patience, 5, 0, 20, false, "seconds spent gathering at most"},
    {:greed, 1, 0.1, 4, false, "weight of the damage a position allows"},
    {:fear, 1.5, 0.1, 8, false, "weight of the damage a position exposes to"},
    {:range, 4, 1, 6, false, "distance casters keep from monsters"},
    {:spacing, 1, 0, 4, false, "how strictly that distance is kept"},
    {:room, 1, 0, 5, false, "how much dead ends are avoided"},
    {:stride, 0.12, 0, 0.8, false, "cost of each step"},
    {:settle, 0.4, 0, 3, false, "how much better another position must be before moving"},
    {:thrift, 0.6, 0, 5, false, "damage each point of mana must bring"},
    {:coin, 0.3, 0, 4, false, "damage each gold coin of a rune must bring"},
    {:hoard, 20, 0, 200, false, "damage lost per second of cooldown spent"},
    {:finish, 100, 0, 600, false, "bonus for a blow that kills"},
    {:drink, 60, 25, 90, false, "percent of mana below which casters drink"},
    {:heal, 60, 35, 90, false, "percent of health below which one heals"},
    {:mend, 70, 35, 95, false, "percent of health below which the druid heals a friend"},
    {:rest, 55, 20, 95, false, "percent of mana needed to look for the next monsters"},
    {:flee, 30, 15, 60, false, "percent of health and mana left that starts a retreat"},
    {:courage, 12, 2, 50, false,
     "percent of the party's health and mana a den may cost per second and still be visited"},
    {:wander, 1, 0.3, 2.5, false, "how much nearby monsters are preferred over many monsters"}
  ]

  @start Map.new(@knobs, fn {name, start, _, _, _, _} -> {name, start} end)
  def start, do: @start
  def knobs, do: @knobs

  @doc """
  Whatever comes in, only known knobs inside their limits come out. Names may be strings,
  as they come from a file or from a model.
  """
  def within(wanted, base \\ @start) do
    Map.new(@knobs, fn {name, _, least, most, whole, _} ->
      given = Map.get(wanted, name, Map.get(wanted, Atom.to_string(name)))
      value = if(is_number(given), do: given, else: Map.fetch!(base, name)) |> max(least) |> min(most)
      {name, if(whole, do: floor(value + 0.5), else: floor(value * 1000 + 0.5) / 1000)}
    end)
  end
end
