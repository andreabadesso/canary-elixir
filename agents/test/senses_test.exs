defmodule Agents.SensesTest do
  use ExUnit.Case, async: true
  alias Agents.{Arms, Reflexes, Senses}

  setup_all do: FakeAtlas.share()

  @me %{"id" => 7, "name" => "Zeca Trovao"}

  defp text(type, text), do: Senses.read(%{"kind" => "text", "type" => type, "text" => text}, @me)

  defp said(text, more \\ %{}) do
    Map.merge(
      %{"kind" => "say", "author" => "Ana", "authorKind" => "player", "authorId" => 9, "type" => 1, "text" => text},
      more
    )
    |> Senses.read(@me)
  end

  test "people are heard, spells and chewing are not" do
    assert [{:note, %{type: :heard, text: "oi", from: "Ana"}}] = said("oi")
    assert said("Exura Gran") == []
    assert said("utevo lux \"x") == []
    assert said("Munch.", %{"type" => 36}) == []
    assert said("Grrr", %{"authorKind" => "monster"}) == []
    assert [{:note, %{type: :npc}}] = said("Hello.", %{"authorKind" => "npc"})
    assert said("oi", %{"authorId" => 7}) == [{:said, "oi"}]
    assert said("exura", %{"authorId" => 7}) == []
  end

  test "a refusal is one only when it answers an order" do
    assert [{:note, %{type: :refused, text: "You are exhausted."}}] = text(21, "You are exhausted.")
    assert text(21, "You are poisoned.") == []
    assert text(21, "Message sent to Ana.") == []
  end

  test "blows, kills and noise" do
    assert text(24, "You lose 12 hitpoints due to an attack by a rat.") == [:hit]
    assert text(31, "Loot of a rat: 3 gold coins.") == [:killed]
    assert text(23, "A rat loses 5 hitpoints due to your attack.") == []
    assert text(18, "") == []
  end

  test "the offers of a merchant" do
    event = %{
      "kind" => "shop",
      "author" => "Xodet",
      "text" => "",
      "extra" => %{"266:0" => "50|0|health potion", "9:2" => "0|7|a|b"}
    }

    assert [{:shop, offers}] = Senses.read(event, @me)
    assert %{id: 266, sub_type: 0, buy: 50, sell: 0, name: "health potion"} in offers
    assert %{id: 9, sub_type: 2, buy: 0, sell: 7, name: "a|b"} in offers
  end

  # ---- reflexes

  defp me(more) do
    FakeWorld.body("Zeca Trovao", 8, "Knight")
    |> Map.merge(%{"hp" => 100, "maxHp" => 100, "mana" => 100, "maxMana" => 100, "creatures" => [], "carried" => []})
    |> Map.merge(Map.new(more, fn {key, value} -> {to_string(key), value} end))
  end

  defp react(me, clocks \\ %{}, doing \\ :nothing),
    do: Reflexes.react(me, Map.merge(Reflexes.rested(100_000), clocks), 100_000, doing) |> elem(0)

  defp carried(ids), do: for(id <- ids, do: %{id: id, name: "x", count: 1})

  test "each heals with what it knows and can pay" do
    assert react(me(hp: 70)) == [{"say", %{text: "exura ico"}}]
    assert react(me(hp: 70, level: 1)) == [{"say", %{text: "exura infir ico"}}]
    # Too little mana for the strong one, enough for the weak one.
    assert react(me(hp: 70, mana: 39)) == [{"say", %{text: "exura infir ico"}}]
    assert react(me(hp: 70, vocation: "None")) == []
    assert react(me(hp: 60, level: 30, vocation: "Druid", mana: 500, maxMana: 500)) == [{"say", %{text: "exura gran"}}]
    assert react(me(hp: 49, level: 30, vocation: "Druid", mana: 500, maxMana: 500)) == [{"say", %{text: "exura vita"}}]
    assert react(me(hp: 73)) == []
    assert react(me(hp: 0)) == []
  end

  test "drinks the strongest potion it may drink, and only when it is bad" do
    drinks = &{"useOn", %{item: %{id: &1}, target: %{self: true}}}
    assert drinks.(266) in react(me(hp: 44, carried: carried([236, 266])))
    assert drinks.(236) in react(me(hp: 44, level: 50, carried: carried([236, 266])))
    assert react(me(hp: 46, mana: 0, carried: carried([266]))) == []
    # Mana only in a fight.
    assert react(me(mana: 10, carried: carried([268]))) == []
    assert react(me(mana: 10, carried: carried([268])), %{hit: 95_000}) == [drinks.(268)]
  end

  test "one potion and one spell at a time" do
    {[_, _], clocks} = Reflexes.react(me(hp: 40, carried: carried([266])), Reflexes.rested(100_000), 100_000, :nothing)
    assert {[], _} = Reflexes.react(me(hp: 40, carried: carried([266])), clocks, 101_000, :nothing)
    assert {[_, _], _} = Reflexes.react(me(hp: 40, carried: carried([266])), clocks, 101_100, :nothing)
  end

  test "eats when it is hurt, and as soon as there is food" do
    assert react(me(hp: 90, carried: carried([3577]))) == [{"use", %{item: %{id: 3577}}}]
    assert react(me(carried: carried([3577]))) == []
    {[], clocks} = Reflexes.react(me(hp: 90), Reflexes.rested(0), 0, :nothing)
    assert {[_], _} = Reflexes.react(me(hp: 90, carried: carried([3577])), clocks, 200, :nothing)
  end

  test "casts at what its weapon does not hurt" do
    wasps = [FakeWorld.wasp(5, {101, 101})]
    druid = [vocation: "Druid", level: 14, target: 5, creatures: wasps, reflexes: %{strike: true}]
    rod = [worn: ["backpack", "snakebite rod"]]
    flame = [{"say", %{text: "exori flam"}}]
    ready = %{strike: 97_000}
    assert react(me(druid ++ rod), ready) == flame
    # Not for whom nobody asked for it.
    assert react(me(Keyword.delete(druid, :reflexes) ++ rod), ready) == []
    # On its way, too, but not when somebody else plays it.
    assert react(me(druid ++ rod), ready, :walking) == flame
    assert react(me(druid ++ rod), ready, :brain) == []
    assert react(me(druid ++ rod), %{strike: 100_001}) == []
    # Other arms and other monsters need no help, and nobody else knows such spells.
    assert react(me(druid ++ [worn: ["necrotic rod"]]), ready) == []

    assert react(me([creatures: [FakeWorld.rat(5, {101, 101})]] ++ Keyword.delete(druid, :creatures) ++ rod), ready) ==
             []

    assert react(me(Keyword.merge(druid ++ rod, level: 13)), ready) == []
    assert react(me(Keyword.merge(druid ++ rod, mana: 19)), ready) == []
  end

  test "a bow with nothing to shoot is as good as none" do
    archer = [vocation: "Druid", level: 47, worn: ["bow", "quiver"], quiver: 0, target: 5, mana: 600]
    archer = archer ++ [creatures: [FakeWorld.rat(5, {101, 101})], reflexes: %{strike: true}]
    arrows = [carried: [%{id: 3447, name: "arrow", count: 9}]]
    assert [{"say", %{text: "exori " <> _}}] = react(me(archer), %{strike: 97_000})
    assert react(me(archer ++ arrows), %{strike: 97_000}) == []
    assert react(me(Keyword.merge(archer, quiver: 3)), %{strike: 97_000}) == []
    refute Arms.helpless?(me(archer), "Rat")
    assert Arms.helpless?(me(Keyword.merge(archer, mana: 0)), "Rat")
    refute Arms.helpless?(me(Keyword.merge(archer, mana: 0) ++ arrows), "Rat")
    # It would still buy arrows for a hunt.
    refute Arms.useless?(me(archer), "Rat")
  end

  test "hits all around it when there are enough of them, and nobody else" do
    # The lore of the tests has all its spells for druids.
    around = fn creatures, more -> Arms.sweep(me([vocation: "Druid", level: 35, creatures: creatures] ++ more)) end
    [first, second, third] = three = for {id, x} <- [{5, 99}, {6, 100}, {7, 101}], do: FakeWorld.rat(id, {x, 101})
    assert around.(three, mana: 115) == "exori"
    assert around.(three, mana: 114) == nil
    assert Arms.sweep(me(vocation: "Druid", level: 34, mana: 115, creatures: three)) == nil
    assert around.([first, second], mana: 115) == nil
    assert around.([first, second, FakeWorld.rat(7, {102, 101})], mana: 115) == nil
    assert around.([first, second, Map.put(third, "master", 1)], mana: 115) == nil
    assert around.([FakeWorld.person("Aldo", {100, 99}) | three], mana: 115) == nil
    assert around.([FakeWorld.person("Aldo", {100, 97}) | three], mana: 115) == "exori"
  end

  test "is helpless without a weapon, a spell or the mana for it" do
    druid = [vocation: "Druid", level: 14, worn: ["snakebite rod"]]
    refute Arms.helpless?(me(druid), "Wasp")
    assert Arms.helpless?(me(Keyword.merge(druid, level: 13)), "Wasp")
    assert Arms.helpless?(me(druid ++ [mana: 19]), "Wasp")
    refute Arms.helpless?(me(druid ++ [mana: 19, carried: carried([268])]), "Wasp")
    refute Arms.helpless?(me(worn: ["steel axe"]), "Wasp") or Arms.helpless?(me(druid), "Rat")
    # Nobody knows what a stranger withstands.
    refute Arms.helpless?(me(Keyword.merge(druid, level: 1)), "Something New")
    assert Arms.hurting(["exori frigo", "exori tera"], "Wasp") == ["exori frigo"]
  end

  test "hits back at what stands next to it, unless it walks or fights already" do
    bitten = %{hit: 99_000}
    rats = [FakeWorld.rat(5, {101, 101})]
    assert react(me(creatures: rats), bitten) == [{"attack", %{creature: 5}}]
    assert react(me(creatures: rats)) == []
    assert react(me(creatures: rats), bitten, :walking) == []

    assert react(me(creatures: rats, hp: 40, carried: carried([266, 3577])), bitten, :brain) == [
             {"use", %{item: %{id: 3577}}}
           ]

    assert react(me(creatures: rats, target: 6), bitten) == []
    assert react(me(creatures: [FakeWorld.rat(5, {103, 100})]), bitten) == []
    # Somebody's summon, and an animal that never bites.
    assert react(me(creatures: [Map.put(hd(rats), "master", "Ana")]), bitten) == []
    assert react(me(creatures: [Map.put(hd(rats), "name", "Deer")]), bitten) == []
  end
end
