defmodule Agents.Hunting.Roster do
  @moduledoc """
  The companions for hire: who they are, how strong one of a given level is, what it wears
  and what it carries.
  """

  @vocations %{mage: "sorcerer", druid: "druid", paladin: "paladin", knight: "knight", monk: "monk"}
  def vocation(role), do: Map.fetch!(@vocations, role)

  @doc "The role of a vocation, promoted or not; nil for whoever has none."
  def role(vocation) do
    name = String.downcase(vocation)
    Enum.find_value(@vocations, fn {role, word} -> if String.contains?(name, word), do: role end)
  end

  # ---- who

  # Each band has one of each vocation and serves one person at a time.
  bands = [
    ["Tito Muralha", "Nina Orvalho", "Davi Certeiro", "Iara Centelha"],
    ["Brasa Forte", "Lua Serena", "Flora Pontaria", "Breno Faisca"],
    ["Olavo Escudeiro", "Rosa Cura", "Igor Flecheiro", "Sofia Trovoada"],
    ["Dora Bigorna", "Caio Ribeiro", "Lia Gaviota", "Otto Fagulha"],
    ["Heitor Rochedo", "Alma Garoa", "Rui Mirante", "Vera Labareda"],
    ["Joana Baluarte", "Enzo Sereno", "Bia Relampeio", "Saulo Tempesta"]
  ]

  @bands (for names <- bands do
            for {name, role} <- Enum.zip(names, [:knight, :druid, :paladin, :mage]) do
              female = name |> String.split(" ") |> hd() |> String.ends_with?("a")

              %{
                name: name,
                role: role,
                vocation: @vocations |> Map.fetch!(role) |> String.to_atom(),
                sex: if(female, do: :female, else: :male)
              }
            end
          end)
  def bands, do: @bands

  # ---- how strong

  @growth %{mage: {5, 30, 10}, druid: {5, 30, 10}, paladin: {10, 15, 20}, knight: {15, 5, 25}, monk: {10, 10, 20}}

  @doc "A character made to measure: trained like a player who takes care of it, not like a champion."
  def recruit(role, level) do
    {hp, mana, cap} = Map.fetch!(@growth, role)
    grown = level - 8
    caster = role in [:mage, :druid]

    magic =
      case role do
        :paladin -> up_to(32, 6 + level * 0.25)
        :monk -> up_to(20, 4 + level * 0.15)
        :knight -> up_to(12, 2 + level * 0.08)
        _ -> up_to(110, 18 + level * 0.8)
      end

    %{
      role: role,
      level: level,
      hp: 185 + grown * hp,
      mana: 90 + grown * mana,
      cap: 470 + grown * cap,
      magic: magic,
      skill: if(caster, do: 12, else: up_to(125, 45 + level * 0.75)),
      shielding: if(caster, do: 20, else: up_to(115, 45 + level * 0.7)),
      attack: if(caster, do: 0, else: up_to(54, 18 + level * 0.5)),
      speed: 110 + level - 1 + if(level >= 30, do: 20, else: 0)
    }
  end

  defp up_to(limit, value), do: min(limit, floor(value + 0.5))

  @doc "Average of one weapon blow, every two seconds."
  def swing(%{role: role, level: level}) when role in [:mage, :druid], do: 30 + level * 0.3
  def swing(%{level: level, skill: skill, attack: attack}), do: (0.0875 * attack * skill + 2 * level / 5) / 2

  # ---- what it wears: from which level, and the item

  # Leather, haste.
  haste_boots = [{0, 3552}, {30, 3079}]

  plate = %{
    # Steel, crown, royal, golden.
    head: [{0, 3351}, {30, 3385}, {60, 3392}, {80, 3365}],
    # Plate, knight, crown, magic plate, prismatic.
    armor: [{0, 3357}, {25, 3370}, {40, 3381}, {60, 3366}, {120, 16110}],
    # Plate, knight, golden.
    legs: [{0, 3557}, {25, 3371}, {60, 3364}],
    feet: haste_boots
  }

  cloth = %{
    # Mystic turban, hat of the mad, gnome.
    head: [{0, 3574}, {40, 3210}, {200, 27647}],
    # Blue robe, focus cape, royal scale, dream shroud, thundermind.
    armor: [{0, 3567}, {40, 8043}, {100, 11687}, {180, 29423}, {200, 22536}],
    # Blue, soulful, gnome.
    legs: [{0, 645}, {180, 32618}, {200, 27649}],
    feet: haste_boots
  }

  # What wears companions down at high levels is melee: protection from it comes first.
  @dress %{
    knight: %{
      # Prismatic, terra.
      head: plate.head ++ [{150, 16109}, {230, 31577}],
      # Ornate, eldritch, falcon.
      armor: plate.armor ++ [{200, 13993}, {250, 36663}, {300, 28719}],
      # Ornate, stitched mutant hide, falcon.
      legs: plate.legs ++ [{185, 13999}, {270, 40589}, {300, 28720}],
      # Cobra.
      feet: haste_boots ++ [{220, 30394}]
    },
    paladin: %{
      # Elite draken, lion, stoic iks, hellstalker.
      head: plate.head ++ [{100, 11689}, {230, 34156}, {250, 44636}, {300, 49532}],
      # Gnome.
      armor: plate.armor ++ [{200, 27648}],
      # Prismatic, fabulous, norcferatu, falcon.
      legs: plate.legs ++ [{150, 16111}, {225, 32617}, {270, 51265}, {300, 28720}],
      feet: haste_boots
    },
    # Midnight tunic, mutant bone kilt.
    druid: %{cloth | armor: cloth.armor ++ [{300, 39165}], legs: cloth.legs ++ [{300, 40595}]},
    # Dawnfire pantaloons.
    mage: %{cloth | legs: cloth.legs ++ [{300, 39166}]},
    monk: cloth
  }

  caster_right = [{0, 3059}, {30, 8072}, {40, 8073}, {180, 29420}, {220, 34153}]

  @weapons %{
    knight: %{
      left: [{0, 3316}, {20, 3323}, {25, 3318}, {40, 14040}, {60, 7389}, {80, 13991}, {130, 8097}, {220, 30398}],
      right: [{0, 3425}, {30, 3436}, {60, 3414}, {100, 3423}, {130, 14000}, {200, 27650}, {250, 34154}, {300, 28722}]
    },
    paladin: %{left: [{0, 3350}, {50, 8027}, {80, 8026}, {150, 35518}, {250, 20084}], right: [{0, 35562}]},
    druid: %{
      left: [
        {0, 3066},
        {13, 3070},
        {19, 3069},
        {22, 8083},
        {26, 3065},
        {33, 3067},
        {37, 8084},
        {42, 8082},
        {65, 16117},
        {150, 35521},
        {220, 30400}
      ],
      right: caster_right
    },
    mage: %{
      left: [
        {0, 3074},
        {13, 3075},
        {19, 3072},
        {26, 3073},
        {33, 3071},
        {37, 8092},
        {42, 8094},
        {65, 16096},
        {150, 35522},
        {220, 34152},
        {270, 30399}
      ],
      right: caster_right
    },
    monk: %{left: [{0, 50181}, {20, 50271}], right: []}
  }

  @backpack 2854

  @doc "What a companion wears, by slot."
  def gear(role, level) do
    dress = Map.fetch!(@dress, role)
    %{left: left, right: right} = Map.fetch!(@weapons, role)
    worn = Map.new(dress, fn {slot, tiers} -> {slot, pick(tiers, level)} end)
    worn = Map.merge(worn, %{left: pick(left, level), backpack: @backpack})
    if right == [], do: worn, else: Map.put(worn, :right, pick(right, level))
  end

  defp pick(tiers, level), do: tiers |> Enum.filter(fn {needed, _} -> level >= needed end) |> List.last() |> elem(1)

  # ---- what it carries

  @arrows [{0, 3447}, {20, 7364}, {40, 7365}, {90, 15793}]
  @mana [{0, 268}, {50, 237}]
  @caster_mana @mana ++ [{80, 238}, {130, 23373}]
  @health [{0, 266}, {50, 236}]
  @knight_health @health ++ [{80, 239}, {130, 7643}, {200, 23375}]
  @paladin_health @health ++ [{80, 7642}, {130, 23374}]
  @potions %{
    266 => "health potion",
    268 => "mana potion",
    236 => "strong health potion",
    237 => "strong mana potion",
    238 => "great mana potion",
    239 => "great health potion",
    7642 => "great spirit potion",
    7643 => "ultimate health potion",
    23373 => "ultimate mana potion",
    23374 => "ultimate spirit potion",
    23375 => "supreme health potion"
  }
  @meat %{id: 3577, count: 50, name: "meat", quiver: false}

  @doc "How much of each thing a companion keeps; refilled whenever it runs low."
  def supplies(role, level) when role in [:mage, :druid] do
    [
      potion(@caster_mana, level, if(level < 80, do: 300, else: 200)),
      if(level >= 30, do: %{id: 3161, count: 200, name: "avalanche rune", quiver: false}),
      if(level >= 45, do: %{id: 3155, count: 200, name: "sudden death rune", quiver: false}),
      @meat
    ]
    |> Enum.reject(&is_nil/1)
  end

  def supplies(:paladin, level) do
    [
      potion(@paladin_health, level, 100),
      potion(if(level < 80, do: @mana, else: [{80, 238}]), level, 200),
      %{id: pick(@arrows, level), count: 400, name: "arrows", quiver: true},
      @meat
    ]
  end

  def supplies(role, level),
    do: [potion(if(role == :knight, do: @knight_health, else: @health), level, 300), potion(@mana, level, 100), @meat]

  defp potion(tiers, level, count) do
    id = pick(tiers, level)
    %{id: id, count: count, name: Map.fetch!(@potions, id), quiver: false}
  end

  @doc """
  What a person on autopilot is kept at: light enough for any bag, since more comes in
  seconds. Less than `least` is not worth a trip.
  """
  def provisions(role, level) do
    runes = if role in [:mage, :druid], do: 40, else: 60

    for item <- supplies(role, level) do
      count =
        cond do
          item.quiver -> 300
          String.contains?(item.name, "rune") -> min(item.count, runes)
          item.name == "meat" -> 10
          true -> min(item.count, 60)
        end

      Map.merge(item, %{count: count, least: ceil(count / 5)})
    end
  end
end
