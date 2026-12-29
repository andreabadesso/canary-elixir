defmodule Agents.Accounts do
  @moduledoc "The accounts and characters this service plays with, in the game's database."

  @elder_druid 6
  @thais 8
  @vocations %{sorcerer: 1, druid: 2, paladin: 3, knight: 4, monk: 9}
  # A man and a woman.
  @looks %{sorcerer: {130, 138}, druid: {130, 138}, paladin: {129, 137}, knight: {131, 139}, monk: {128, 136}}
  # Fist, club, sword, axe, distance, shielding and magic of somebody who trained up to level 8.
  @skills %{
    knight: [10, 30, 30, 30, 10, 30, 1],
    paladin: [10, 10, 10, 10, 35, 25, 3],
    monk: [35, 10, 10, 10, 10, 25, 2],
    sorcerer: [10, 10, 10, 10, 10, 15, 8],
    druid: [10, 10, 10, 10, 10, 15, 8]
  }
  # More than the stock 470: the starter armour alone would fill a knight up.
  @capacity 650
  @balance 1_000

  @doc """
  The id of a character, which is made if there is none. Nobody enters its account by
  hand: what stands in the place of the password is not the hash of anything.
  """
  def character(name, login), do: find(name) || make(name, login, vocation: @elder_druid, sex: 1, looktype: 130)

  @doc "The same for a synthetic player: a character like those people make for themselves."
  def player(%{name: name, vocation: vocation, sex: sex}, login) do
    find(name) || make(name, login, beginner(vocation, sex))
  end

  @doc "What a new character of this vocation is like, `:male` or `:female`."
  def beginner(vocation, sex) do
    {man, woman} = @looks[vocation]

    skills =
      Enum.zip(
        [:skill_fist, :skill_club, :skill_sword, :skill_axe, :skill_dist, :skill_shielding, :maglevel],
        @skills[vocation]
      )

    colors = for part <- [:lookhead, :lookbody, :looklegs, :lookfeet], do: {part, :rand.uniform(133) - 1}

    [
      vocation: @vocations[vocation],
      sex: if(sex == :male, do: 1, else: 0),
      looktype: if(sex == :male, do: man, else: woman)
    ] ++
      [health: 185, healthmax: 185, mana: 90, manamax: 90, experience: 4_200, cap: @capacity, balance: @balance] ++
      colors ++ skills
  end

  defp find(name) do
    with [[id]] <- rows("SELECT id FROM players WHERE name = ? AND deletion = 0", [name]), do: id, else: ([] -> nil)
  end

  defp make(name, login, build) do
    rows("INSERT IGNORE INTO accounts (name, password, email, creation) VALUES (?, 'locked', ?, ?)", [
      login,
      "#{login}@agents",
      System.os_time(:second)
    ])

    [[account]] = rows("SELECT id FROM accounts WHERE name = ?", [login])
    insert(name, account, build)
    find(name)
  end

  @doc "Puts a character into an account; `build` is what `beginner/2` answers."
  def insert(name, account, build) do
    values = [name: name, group_id: 1, account_id: account, level: 8, town_id: @thais, conditions: ""] ++ build
    marks = Enum.map_join(values, ", ", fn _ -> "?" end)
    rows("INSERT INTO players (#{Enum.map_join(values, ", ", &elem(&1, 0))}) VALUES (#{marks})", Keyword.values(values))
  end

  @doc "A druid of level 20, in good health, who wakes up here. Only for who is not in the world."
  def tailor(id, %{"x" => x, "y" => y, "z" => z}) do
    rows(
      """
      UPDATE players SET vocation = ?, level = 20, experience = 98800, health = 245, healthmax = 245, mana = 450, manamax = 450,
        cap = 9000, maglevel = 34, manaspent = 0, skill_fist = 12, skill_club = 12, skill_sword = 12, skill_axe = 12, skill_dist = 12,
        skill_shielding = 20, stamina = 2520, soul = 100, skull = 0, skulltime = 0, conditions = '', blessings1 = 1, blessings2 = 1,
        blessings3 = 1, blessings4 = 1, blessings5 = 1, blessings6 = 1, blessings7 = 1, blessings8 = 1, posx = ?, posy = ?, posz = ?
      WHERE id = ?
      """,
      [@elder_druid, x, y, z, id]
    )

    :ok
  end

  @doc "Somebody of this build, as `Agents.Hunting.Roster.recruit/2` makes them, who wakes up at a place."
  def tailor(id, vocation, build, {x, y, z}) do
    %{level: level, skill: skill} = build
    promotion = if level >= 20, do: if(vocation == :monk, do: 1, else: 4), else: 0
    experience = div(50 * (level ** 3 - 6 * level ** 2 + 17 * level - 12), 3)

    rows(
      """
      UPDATE players SET vocation = ?, level = ?, experience = ?, health = ?, healthmax = ?, mana = ?, manamax = ?, cap = 9000,
        maglevel = ?, manaspent = 0, skill_fist = ?, skill_club = ?, skill_sword = ?, skill_axe = ?, skill_dist = ?, skill_shielding = ?,
        stamina = 2520, soul = 100, skull = 0, skulltime = 0, conditions = '', blessings1 = 1, blessings2 = 1, blessings3 = 1,
        blessings4 = 1, blessings5 = 1, blessings6 = 1, blessings7 = 1, blessings8 = 1, posx = ?, posy = ?, posz = ?
      WHERE id = ?
      """,
      [@vocations[vocation] + promotion, level, experience, build.hp, build.hp, build.mana, build.mana, build.magic] ++
        List.duplicate(skill, 5) ++ [build.shielding, x, y, z, id]
    )

    :ok
  end

  # ---- memories: a view of the notes that holds nobody else's (nix/sql/agents.sql)

  @doc "What a synthetic player remembers, as it was written, or nil."
  def memory(id) do
    with [[body]] <- rows("SELECT body FROM canary_agents.memories WHERE player_id = ?", [id]),
         do: body,
         else: ([] -> nil)
  end

  def remember(id, body) do
    now = System.os_time(:millisecond)

    with [] <- rows("SELECT player_id FROM canary_agents.memories WHERE player_id = ?", [id]),
         do:
           rows("INSERT INTO canary_agents.memories (player_id, topic, body, updated_at) VALUES (?, 'life', ?, ?)", [
             id,
             body,
             now
           ]),
         else: (_ ->
                  rows("UPDATE canary_agents.memories SET body = ?, updated_at = ? WHERE player_id = ?", [body, now, id]))

    :ok
  end

  defp rows(sql, values), do: MyXQL.query!(Agents.Database, sql, values).rows || []
end
