defmodule Agents.Memory do
  @moduledoc """
  What a player remembers: a diary, what it thinks of the people it met, last met last,
  and the places that killed it (`Agents.Deadly`). Kept as the gateway writes it, so that
  either of them can play the character; the gateway knows nothing of the places.
  """
  @memories 14
  @people 30

  def new, do: %{diary: [], people: [], deadly: []}

  def add(memory, person, %{remember: remember, about_player: about}) do
    diary = if remember, do: Enum.take(memory.diary ++ [remember], -@memories), else: memory.diary
    people = List.keydelete(memory.people, person, 0)
    people = if about, do: Enum.take(people ++ [{person, about}], -@people), else: memory.people
    %{memory | diary: diary, people: people}
  end

  def read(nil), do: new()

  def read(text) do
    # As pairs: a map would forget who came first.
    {fields, _, _} = JSON.decode(text, nil, object_finish: fn pairs, outer -> {Enum.reverse(pairs), outer} end)
    fields = Map.new(fields)
    deadly = for [x, y, z, until] <- fields["deadly"] || [], do: {{x, y, z}, until}
    %{diary: fields["diary"] || [], people: fields["people"] || [], deadly: deadly}
  end

  def write(%{diary: diary, people: people, deadly: deadly}) do
    people = Enum.map_intersperse(people, ",", fn {name, about} -> [JSON.encode!(name), ":", JSON.encode!(about)] end)
    places = for {{x, y, z}, until} <- deadly, do: [x, y, z, until]
    places = if places == [], do: [], else: [~s(,"deadly":), JSON.encode!(places)]
    IO.iodata_to_binary([~s({"diary":), JSON.encode!(diary), ~s(,"people":{), people, "}", places, "}"])
  end
end
