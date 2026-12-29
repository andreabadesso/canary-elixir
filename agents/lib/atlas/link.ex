defmodule Atlas.Link do
  @moduledoc """
  A way from one tile to another that is not a step: entering `at`, or using it from
  next to it, puts you on `to`. Captains and their like are links of the kind `:npc`,
  with what to say to whom and what it costs.
  """
  defstruct [:kind, :at, :to, :item, :npc, :keyword, :quest, cost: 0]

  @kinds ~w(step teleport ladder grate rope shovel npc)a
  def kind(name), do: Enum.find(@kinds, &(Atom.to_string(&1) == name)) || raise(ArgumentError, "no such link: #{name}")

  @doc "The small form the atlas keeps, in ids."
  def pack(%__MODULE__{} = link, id) do
    fare = if link.kind == :npc, do: {link.npc, link.keyword, link.cost, link.quest}
    {link.kind, id.(link.at), id.(link.to), link.item, fare}
  end

  def unpack({kind, at, to, item, fare}, position) do
    {npc, keyword, cost, quest} = fare || {nil, nil, 0, nil}

    %__MODULE__{
      kind: kind,
      at: position.(at),
      to: position.(to),
      item: item,
      npc: npc,
      keyword: keyword,
      cost: cost,
      quest: quest
    }
  end
end
