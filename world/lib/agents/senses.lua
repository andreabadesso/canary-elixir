-- What an agent-controlled character can perceive, as plain tables ready for
-- Json.encode. Limited to what a game client would show the same character.

AgentSenses = {}

local VIEW_X, VIEW_Y = 8, 6

local SLOTS = {
	[CONST_SLOT_HEAD] = "head",
	[CONST_SLOT_NECKLACE] = "necklace",
	[CONST_SLOT_BACKPACK] = "backpack",
	[CONST_SLOT_ARMOR] = "armor",
	[CONST_SLOT_RIGHT] = "right_hand",
	[CONST_SLOT_LEFT] = "left_hand",
	[CONST_SLOT_LEGS] = "legs",
	[CONST_SLOT_FEET] = "feet",
	[CONST_SLOT_RING] = "ring",
	[CONST_SLOT_AMMO] = "ammo",
}
AgentSenses.slots = SLOTS

local CONDITIONS = {
	[CONDITION_POISON] = "poisoned",
	[CONDITION_FIRE] = "burning",
	[CONDITION_ENERGY] = "electrified",
	[CONDITION_BLEEDING] = "bleeding",
	[CONDITION_PARALYZE] = "paralyzed",
	[CONDITION_DRUNK] = "drunk",
	[CONDITION_CURSED] = "cursed",
	[CONDITION_HASTE] = "hasted",
	[CONDITION_INFIGHT] = "in_fight",
	[CONDITION_MANASHIELD] = "mana_shield",
	[CONDITION_INVISIBLE] = "invisible",
}

local function position(pos)
	return { x = pos.x, y = pos.y, z = pos.z }
end

function AgentSenses.item(item)
	local data = { id = item:getId(), name = item:getName(), count = item:getCount() }
	local itemType = ItemType(item:getId())
	if itemType:isFluidContainer() then
		data.count = 1
		data.fluid = item:getSubType()
	elseif item:getCharges() > 0 then
		data.charges = item:getCharges()
	end
	return data
end

local function creature(viewer, other)
	local pos = other:getPosition()
	local data = {
		id = other:getId(),
		name = other:getName(),
		x = pos.x,
		y = pos.y,
		z = pos.z,
		hp = math.ceil(other:getHealth() * 100 / math.max(1, other:getMaxHealth())),
	}
	if other:isPlayer() then
		data.kind = "player"
		data.level = other:getLevel()
		data.vocation = other:getVocation():getName()
		data.agent = Agent.isControlled(other:getId()) or nil
		local skull = other:getSkull()
		if skull ~= SKULL_NONE then
			data.skull = skull
		end
		local party = viewer:getParty()
		if party and other:getParty() == party then
			data.party = true
		end
	elseif other:isNpc() then
		data.kind = "npc"
		data.hp = nil
	else
		data.kind = "monster"
		local master = other:getMaster()
		if master then
			data.master = master:getName()
		end
		local prey = other:getTarget()
		if prey then
			data.prey = prey:getId()
		end
	end
	return data
end

function AgentSenses.creatures(player)
	local list = Json.array()
	local floor = player:getPosition().z
	for _, other in ipairs(Game.getSpectators(player:getPosition(), false, false, VIEW_X, VIEW_X, VIEW_Y, VIEW_Y)) do
		-- Spectators include whoever hears through the floor; agents cannot reach them.
		if other ~= player and other:getPosition().z == floor and not other:isInGhostMode() and other:getHealth() > 0 then
			list[#list + 1] = creature(player, other)
		end
	end
	return list
end

-- Where the leader of the party is: members can always find the way to them.
local function lead(player)
	local party = player:getParty()
	local leader = party and party:getLeader()
	if not leader or leader == player then
		return nil
	end
	local data = position(leader:getPosition())
	data.id = leader:getId()
	return data
end

-- The part that changes every moment.
function AgentSenses.state(player)
	local id = player:getId()
	local target = player:getTarget()
	local follow = player:getFollowCreature()
	local conditions = Json.array()
	for condition, name in pairs(CONDITIONS) do
		if player:hasCondition(condition) then
			conditions[#conditions + 1] = name
		end
	end
	local tile = player:getTile()
	return {
		id = id,
		guid = player:getGuid(),
		name = player:getName(),
		pos = position(player:getPosition()),
		hp = player:getHealth(),
		maxHp = player:getMaxHealth(),
		mana = player:getMana(),
		maxMana = player:getMaxMana(),
		level = player:getLevel(),
		exp = player:getExperience(),
		magic = player:getMagicLevel(),
		vocation = player:getVocation():getName(),
		cap = math.floor(player:getFreeCapacity() / 100),
		soul = player:getSoul(),
		stamina = player:getStamina(),
		gold = player:getMoney(),
		bank = player:getBankBalance(),
		town = player:getTown():getName(),
		target = target and target:getId() or nil,
		follow = follow and follow:getId() or nil,
		walking = Agent.isWalking(id),
		client = Agent.hasClient(id),
		pz = tile and tile:hasFlag(TILESTATE_PROTECTIONZONE) or false,
		pzLocked = player:isPzLocked(),
		speed = player:getSpeed(),
		lead = lead(player),
		conditions = conditions,
		creatures = AgentSenses.creatures(player),
	}
end

local function contents(container, depth, budget)
	local list = Json.array()
	for index = 0, container:getSize() - 1 do
		local item = container:getItem(index)
		if item and budget.left > 0 then
			budget.left = budget.left - 1
			local data = AgentSenses.item(item)
			data.index = index
			if item:isContainer() and depth > 0 then
				data.items = contents(Container(item.uid) or item, depth - 1, budget)
			end
			list[#list + 1] = data
		end
	end
	return list
end

function AgentSenses.inventory(player)
	local equipment = {}
	local budget = { left = 400 }
	for slot, name in pairs(SLOTS) do
		local item = player:getSlotItem(slot)
		if item then
			local data = AgentSenses.item(item)
			if item:isContainer() then
				data.capacity = item:getCapacity()
				data.items = contents(item, 4, budget)
			end
			equipment[name] = data
		end
	end
	return { equipment = equipment, gold = player:getMoney(), bank = player:getBankBalance(), cap = math.floor(player:getFreeCapacity() / 100) }
end

-- Containers open on the character's screen, own bags included.
function AgentSenses.windows(player)
	local list = Json.array()
	for window = 0, 15 do
		local container = player:getContainerById(window)
		if container then
			local mine = container:getTopParent() == player
			local entry = { window = window, id = container:getId(), name = container:getName(), mine = mine, capacity = container:getCapacity() }
			if not mine then
				entry.items = contents(container, 1, { left = 200 })
			end
			list[#list + 1] = entry
		end
	end
	return list
end

-- Everything of interest lying on the visible tiles.
function AgentSenses.scan(player)
	local center = player:getPosition()
	local list = Json.array()
	for y = center.y - VIEW_Y, center.y + VIEW_Y do
		for x = center.x - VIEW_X, center.x + VIEW_X do
			local tile = Tile(x, y, center.z)
			if tile then
				for _, item in ipairs(tile:getItems() or {}) do
					local itemType = ItemType(item:getId())
					local name = item:getName()
					if name ~= "" and #list < 250 then
						local useful = itemType:isPickupable() or itemType:isContainer() or itemType:isDoor() or itemType:isMovable() or itemType:isMagicField() or itemType:isReadable() or item:getActionId() > 0 or item:getUniqueId() < 65536 and item:getUniqueId() > 0
						if useful then
							local data = AgentSenses.item(item)
							data.x, data.y = x, y
							data.corpse = itemType:isCorpse() or nil
							data.container = itemType:isContainer() or nil
							data.door = itemType:isDoor() or nil
							data.field = itemType:isMagicField() or nil
							data.pickup = itemType:isPickupable() or nil
							list[#list + 1] = data
						end
					end
				end
			end
		end
	end
	return { center = position(center), items = list }
end

local SKILLS = {
	[SKILL_FIST] = "fist",
	[SKILL_CLUB] = "club",
	[SKILL_SWORD] = "sword",
	[SKILL_AXE] = "axe",
	[SKILL_DISTANCE] = "distance",
	[SKILL_SHIELD] = "shielding",
	[SKILL_FISHING] = "fishing",
}

function AgentSenses.skills(player)
	local skills = { magic = { level = player:getMagicLevel() } }
	for skill, name in pairs(SKILLS) do
		skills[name] = { level = player:getEffectiveSkillLevel(skill), percent = player:getSkillPercent(skill) }
	end
	local level = player:getLevel()
	return {
		skills = skills,
		level = level,
		exp = player:getExperience(),
		expForNextLevel = Game.getExperienceForLevel(level + 1) - player:getExperience(),
		speed = player:getSpeed(),
		blessings = player:getBlessingCount(),
		premium = player:isPremium(),
		sex = player:getSex() == PLAYERSEX_FEMALE and "female" or "male",
	}
end

function AgentSenses.spells(player)
	local list = Json.array()
	for _, spell in ipairs(player:getInstantSpells()) do
		list[#list + 1] = { name = spell.name, words = spell.words, level = spell.level, mana = spell.mana, manaPercent = spell.manapercent > 0 and spell.manapercent or nil }
	end
	table.sort(list, function(a, b)
		return a.level < b.level
	end)
	return list
end

function AgentSenses.quests(player)
	local list = Json.array()
	for questId, quest in pairs(Quests or {}) do
		if type(questId) == "number" and player:questIsStarted(questId) then
			local missions = Json.array()
			for missionId = 1, #quest.missions do
				if player:missionIsStarted(questId, missionId) then
					missions[#missions + 1] = {
						name = player:getMissionName(questId, missionId),
						description = player:getMissionDescription(questId, missionId),
						done = player:missionIsCompleted(questId, missionId),
					}
				end
			end
			list[#list + 1] = { name = quest.name, done = player:questIsCompleted(questId), missions = missions }
		end
	end
	return list
end

function AgentSenses.party(player)
	local party = player:getParty()
	if not party then
		return { members = Json.array(), invited = Json.array() }
	end
	local function names(list)
		local result = Json.array()
		for _, member in ipairs(list or {}) do
			result[#result + 1] = { id = member:getId(), name = member:getName(), level = member:getLevel(), pos = position(member:getPosition()) }
		end
		return result
	end
	local leader = party:getLeader()
	return { leader = leader:getName(), leaderPos = position(leader:getPosition()), members = names(party:getMembers()), invited = names(party:getInvitees()), sharedExperience = party:isSharedExperienceActive() }
end

function AgentSenses.online()
	local list = Json.array()
	for _, player in ipairs(Game.getPlayers()) do
		if not player:isInGhostMode() then
			list[#list + 1] = { id = player:getId(), name = player:getName(), level = player:getLevel(), vocation = player:getVocation():getName(), agent = Agent.isControlled(player:getId()) }
		end
	end
	return list
end

local ELEMENTS = {
	[COMBAT_PHYSICALDAMAGE] = "physical",
	[COMBAT_ENERGYDAMAGE] = "energy",
	[COMBAT_EARTHDAMAGE] = "earth",
	[COMBAT_FIREDAMAGE] = "fire",
	[COMBAT_ICEDAMAGE] = "ice",
	[COMBAT_HOLYDAMAGE] = "holy",
	[COMBAT_DEATHDAMAGE] = "death",
}

-- Bestiary for the gateway: one record per monster type.
function AgentSenses.bestiary()
	local list = Json.array()
	for name, monsterType in pairs(Game.getMonsterTypes()) do
		local loot = Json.array()
		for _, drop in ipairs(monsterType:getLoot()) do
			loot[#loot + 1] = { id = drop.itemId, name = ItemType(drop.itemId):getName(), chance = drop.chance, max = drop.maxCount }
		end
		local elements = {}
		for element, percent in pairs(monsterType:getElementList()) do
			if ELEMENTS[element] and percent ~= 0 then
				elements[ELEMENTS[element]] = percent
			end
		end
		local strongest = 0
		for _, attack in ipairs(monsterType:getAttackList()) do
			strongest = math.max(strongest, math.abs(attack.minCombatValue or 0), math.abs(attack.maxCombatValue or 0))
		end
		list[#list + 1] = {
			name = monsterType:name(),
			hp = monsterType:maxHealth(),
			exp = monsterType:experience(),
			speed = monsterType:baseSpeed(),
			armor = monsterType:armor(),
			defense = monsterType:defense(),
			hostile = monsterType:isHostile(),
			boss = monsterType:isRewardBoss(),
			maxHit = strongest,
			class = monsterType:Bestiaryclass(),
			elements = elements,
			loot = loot,
		}
	end
	return list
end
