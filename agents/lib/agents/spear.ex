defmodule Agents.Spear do
  @moduledoc """
  What a synthetic paladin throws while there is nothing to shoot. Monsters drop spears, and
  whoever has shot the last arrow deep in a cave may carry two dozen of them. The bow is in
  the bag meanwhile, and comes back with the first arrows.
  """
  alias Agents.{Acts, Arms, Body, Tidy}

  @spear "spear"

  @doc "Whether the bow is in the bag for now."
  def held?(me), do: me["vocation"] =~ ~r/paladin/i and Arms.ammunition(me) == nil and bow(me) != nil

  @doc "What it shoots or, while the bow is in the bag, will shoot again; or nil."
  def ammunition(me), do: Arms.ammunition(me) || if(held?(me), do: Arms.ammunition(%{"worn" => bows(me)}))

  @doc "The bows it carries, by name."
  def bows(me), do: for(%{name: name} <- me["carried"], name =~ ~r/\b(cross)?bow\b/, uniq: true, do: name)

  @doc "What a paladin neither sells nor throws away because of this, by name."
  def kept(me) do
    if me["vocation"] =~ ~r/paladin/i,
      do: [@spear | if(held?(me), do: bows(me), else: [])],
      else: []
  end

  @doc "Takes the spears instead of a bow with nothing to shoot, and answers with what the character has then."
  def take_up(name, me) do
    if me["vocation"] =~ ~r/paladin/i and Arms.empty?(me) and Acts.count(me, @spear) > 0 do
      # The bow needs a free slot.
      me = Tidy.tidy(name)
      hand(name, Enum.find(me["carried"], &(&1.name == @spear)))
      Body.look_in_bags(name)
    else
      me
    end
  end

  @doc "Takes the bow again once there is something to shoot or no spear left, and answers like `take_up/2`."
  def put_away(name, me) do
    if held?(me) and (loaded?(me) or @spear not in me["worn"]) do
      hand(name, bow(me))
      Body.look_in_bags(name)
    else
      me
    end
  end

  defp loaded?(me), do: (me["quiver"] || 0) > 0 or Acts.count(me, ammunition(me)) > 0

  defp bow(me), do: Enum.find(me["carried"], &(&1.name in bows(me)))

  defp hand(_, nil), do: :ok

  defp hand(name, item),
    do: Acts.act(name, "move", %{item: %{id: item.id}, to: %{slot: "left_hand"}, count: item.count})
end
