-- Orders the gateway may give to an agent-controlled character. Each handler
-- receives (player, args) and returns data, or nil and an error message.
-- Items are never trusted by position alone: every reference is resolved here
-- against what the character carries, has open or can see.

AgentCommands = {}

local SLOT_IDS = {}
for id, name in pairs(AgentSenses.slots) do
	SLOT_IDS[name] = id
end

local function toPosition(ref)
	if type(ref) ~= "table" or not ref.x or not ref.y or not ref.z then
		return nil
	end
	return Position(ref.x, ref.y, ref.z)
end

local function findInside(container, itemId)
	for index = 0, container:getSize() - 1 do
		local item = container:getItem(index)
		if item then
			if item:getId() == itemId then
				return item
			end
			if item:isContainer() then
				local inner = findInside(item, itemId)
				if inner then
					return inner
				end
			end
		end
	end
end

-- Bags first, so "drink a potion" never means "take off the boots".
local function findCarried(player, itemId)
	local backpack = player:getSlotItem(CONST_SLOT_BACKPACK)
	if backpack and backpack:isContainer() then
		local item = findInside(backpack, itemId)
		if item then
			return item
		end
	end
	for slot in pairs(AgentSenses.slots) do
		local item = player:getSlotItem(slot)
		if item then
			if item:getId() == itemId then
				return item
			end
			if slot ~= CONST_SLOT_BACKPACK and item:isContainer() then
				local inner = findInside(item, itemId)
				if inner then
					return inner
				end
			end
		end
	end
end

local function findOnTile(position, itemId)
	local tile = Tile(position)
	if not tile then
		return nil, "nothing at that position"
	end
	if itemId then
		local item = tile:getItemById(itemId)
		if item then
			return item
		end
		local ground = tile:getGround()
		if ground and ground:getId() == itemId then
			return ground
		end
		return nil, "that item is not at that position"
	end
	return tile:getTopDownItem() or tile:getTopTopItem() or tile:getGround()
end

-- { slot } | { window, index } | { x, y, z[, id] } | { id }
local function resolve(player, ref)
	if type(ref) ~= "table" then
		return nil, "missing item reference"
	end
	local item, problem
	if ref.slot then
		item = SLOT_IDS[ref.slot] and player:getSlotItem(SLOT_IDS[ref.slot])
		problem = "that equipment slot is empty"
	elseif ref.window then
		local container = player:getContainerById(ref.window)
		if not container then
			return nil, "that container window is not open"
		end
		item = container:getItem(ref.index or 0)
		problem = "that container position is empty"
	elseif ref.x then
		item, problem = findOnTile(toPosition(ref), ref.id)
	elseif ref.id then
		item = findCarried(player, ref.id)
		problem = "you do not carry that item"
	end
	if not item then
		return nil, problem or "item not found"
	end
	if ref.id and item:getId() ~= ref.id then
		return nil, "a different item is there now"
	end
	return item
end

local function locate(player, ref)
	local item, problem = resolve(player, ref)
	if not item then
		return nil, problem
	end
	local position, stackPos = Agent.locate(player:getId(), item)
	if not position then
		return nil, "that container has to be opened first"
	end
	return { item = item, id = item:getId(), position = position, stackPos = stackPos }
end

function AgentCommands.walk(player, args)
	return Agent.walk(player:getId(), args.dirs or {}) or nil, "invalid path"
end

function AgentCommands.stop(player)
	return Agent.stop(player:getId())
end

function AgentCommands.turn(player, args)
	return Agent.turn(player:getId(), args.dir) or nil, "invalid direction"
end

local TALK = { say = TALKTYPE_SAY, whisper = TALKTYPE_WHISPER, yell = TALKTYPE_YELL, npc = TALKTYPE_PRIVATE_PN, private = TALKTYPE_PRIVATE_TO, channel = TALKTYPE_CHANNEL_Y }

function AgentCommands.say(player, args)
	local kind = TALK[args.mode or "say"]
	if not kind then
		return nil, "unknown way of talking"
	end
	return Agent.say(player:getId(), kind, args.text or "", args.to or "", args.channel or 0) or nil, "messages must have 1 to 255 characters"
end

function AgentCommands.attack(player, args)
	return Agent.attack(player:getId(), args.creature or 0) or nil, "that creature cannot be attacked"
end

function AgentCommands.follow(player, args)
	return Agent.follow(player:getId(), args.creature or 0)
end

function AgentCommands.modes(player, args)
	return Agent.setFightModes(player:getId(), args.fight or 1, args.chase ~= false, args.secure ~= false)
end

function AgentCommands.use(player, args)
	local from, problem = locate(player, args.item)
	if not from then
		return nil, problem
	end
	local itemType = ItemType(from.id)
	if itemType:isMultiUse() then
		return nil, itemType:getName() .. " has to be used on something: give a target"
	end
	return Agent.useItem(player:getId(), from.position, from.stackPos, from.id)
end

function AgentCommands.useOn(player, args)
	local from, problem = locate(player, args.item)
	if not from then
		return nil, problem
	end
	local target = args.target or {}
	if target.creature or target.self then
		return Agent.useOnCreature(player:getId(), from.position, from.stackPos, target.self and player:getId() or target.creature, from.id)
	end
	local to
	to, problem = locate(player, target)
	if not to then
		return nil, problem
	end
	return Agent.useItemOn(player:getId(), from.position, from.stackPos, from.id, to.position, to.stackPos, to.id)
end

function AgentCommands.move(player, args)
	local from, problem = locate(player, args.item)
	if not from then
		return nil, problem
	end
	local to = args.to or {}
	local destination
	if to.slot == "bag" then
		-- Slot "bag": anywhere inside the main backpack.
		local backpack = player:getSlotItem(CONST_SLOT_BACKPACK)
		if not backpack then
			return nil, "you are not wearing a backpack"
		end
		destination = Position(CONTAINER_POSITION, CONST_SLOT_BACKPACK, 0)
	elseif to.slot then
		if not SLOT_IDS[to.slot] then
			return nil, "unknown equipment slot"
		end
		destination = Position(CONTAINER_POSITION, SLOT_IDS[to.slot], 0)
	elseif to.window then
		if not player:getContainerById(to.window) then
			return nil, "that container window is not open"
		end
		destination = Position(CONTAINER_POSITION, 64 + to.window, to.index or 254)
	else
		destination = toPosition(to)
	end
	if not destination then
		return nil, "missing destination"
	end
	local count = math.max(1, math.min(args.count or from.item:getCount(), from.item:getCount(), 100))
	return Agent.moveItem(player:getId(), from.position, from.id, from.stackPos, destination, count)
end

function AgentCommands.look(player, args)
	local target = args.target or {}
	if target.creature then
		return Agent.lookCreature(player:getId(), target.creature)
	end
	local at, problem = locate(player, target)
	if not at then
		return nil, problem
	end
	return Agent.look(player:getId(), at.position, at.stackPos, at.id)
end

function AgentCommands.loot(player, args)
	local position = toPosition(args)
	local tile = position and Tile(position)
	if not tile then
		return nil, "nothing at that position"
	end
	local looted = 0
	for _, item in ipairs(tile:getItems() or {}) do
		if item:isContainer() and ItemType(item:getId()):isCorpse() and item:getSize() > 0 then
			Agent.loot(player:getId(), position, item:getId(), tile:getThingIndex(item))
			looted = looted + 1
		end
	end
	if looted == 0 then
		return nil, "no corpse with loot at that position"
	end
	return { corpses = looted }
end

function AgentCommands.closeWindow(player, args)
	return Agent.closeContainer(player:getId(), args.window or 0)
end

function AgentCommands.buy(player, args)
	return Agent.buy(player:getId(), args.id, args.subType or 0, args.count or 1, args.ignoreCap or false, args.inBackpacks or false)
end

function AgentCommands.sell(player, args)
	return Agent.sell(player:getId(), args.id, args.subType or 0, args.count or 1)
end

function AgentCommands.closeShop(player)
	return Agent.closeShop(player:getId())
end

function AgentCommands.trade(player, args)
	local from, problem = locate(player, args.item)
	if not from then
		return nil, problem
	end
	return Agent.trade(player:getId(), from.position, from.stackPos, args.partner, from.id)
end

function AgentCommands.acceptTrade(player)
	return Agent.acceptTrade(player:getId())
end

function AgentCommands.closeTrade(player)
	return Agent.closeTrade(player:getId())
end

function AgentCommands.party(player, args)
	local id = player:getId()
	if args.action == "invite" then
		return Agent.partyInvite(id, args.target)
	elseif args.action == "join" then
		return Agent.partyJoin(id, args.target)
	elseif args.action == "leave" then
		return Agent.partyLeave(id)
	elseif args.action == "share" then
		return Agent.partyShare(id, args.active ~= false)
	end
	return AgentSenses.party(player)
end

function AgentCommands.modal(player, args)
	return Agent.answerModal(player:getId(), args.window, args.button, args.choice)
end

-- Shows text over the character without anyone else reading it as speech.
function AgentCommands.think(player, args)
	player:say((args.text or ""):sub(1, 120), TALKTYPE_MONSTER_SAY, false, 0, player:getPosition())
	return true
end

function AgentCommands.tellOwner(player, args)
	player:sendTextMessage(MESSAGE_EVENT_ADVANCE, "[Claude] " .. (args.text or ""):sub(1, 500))
	return { delivered = Agent.hasClient(player:getId()) }
end

function AgentCommands.state(player)
	return AgentSenses.state(player)
end

function AgentCommands.inventory(player)
	return AgentSenses.inventory(player)
end

function AgentCommands.windows(player)
	return AgentSenses.windows(player)
end

function AgentCommands.scan(player)
	return AgentSenses.scan(player)
end

function AgentCommands.skills(player)
	return AgentSenses.skills(player)
end

function AgentCommands.spells(player)
	return AgentSenses.spells(player)
end

function AgentCommands.quests(player)
	return AgentSenses.quests(player)
end

function AgentCommands.despawn(player, args)
	local ok, problem = Agent.despawn(player:getId(), args.force or false)
	return ok, problem
end

-- Orders that do not need a character in the world.
AgentWorldCommands = {}

-- With all blessings a death drops nothing: what hired companions wear and carry must not
-- end up on the market. Only for them and the synthetic players: everybody else buys their blessings.
local function protect(companion)
	for blessing = 1, 8 do
		if not companion:hasBlessing(blessing) then
			companion:addBlessing(blessing, 1)
		end
	end
end

function AgentWorldCommands.spawn(args)
	local id, problem = Agent.spawn(args.name or "")
	if not id then
		return nil, problem
	end
	local player = Player(id)
	-- Only a first choice: whoever said "!autoloot off" keeps it off.
	if player and Features and Features.AutoLoot and player:getFeature(Features.AutoLoot) == nil then
		player:setFeature(Features.AutoLoot, 2)
	end
	if player then
		player:registerEvent("AgentPartyDeath")
		if args.companion then
			protect(player)
		end
	end
	return { id = id }
end

function AgentWorldCommands.online()
	return AgentSenses.online()
end

function AgentWorldCommands.bestiary()
	return AgentSenses.bestiary()
end

function AgentWorldCommands.broadcast(args)
	Game.broadcastMessage(AgentLatin(tostring(args.text or "")):sub(1, 250), MESSAGE_GAME_HIGHLIGHT)
	return true
end

local GEAR_SLOTS = {
	head = CONST_SLOT_HEAD,
	armor = CONST_SLOT_ARMOR,
	legs = CONST_SLOT_LEGS,
	feet = CONST_SLOT_FEET,
	left = CONST_SLOT_LEFT,
	right = CONST_SLOT_RIGHT,
	backpack = CONST_SLOT_BACKPACK,
}

-- Companions carry what the gateway says, no more: old things go away first.
-- A bag without a free slot would refuse with an error in the log: then the
-- things go wherever they still fit, or nowhere. The same for what is too heavy.
local function pack(owner, container, id, wanted)
	local weight = math.max(1, ItemType(id):getWeight(1))
	local missing = math.min(wanted - container:getItemCountById(id), math.floor(owner:getFreeCapacity() / weight))
	while missing > 0 do
		local count = math.min(100, missing)
		if container:getEmptySlots() < 1 then
			owner:addItem(id, count, false)
			return
		end
		if not container:addItem(id, count) then
			return
		end
		missing = missing - count
	end
end

local function supply(companion, bag)
	local backpack = companion:getSlotItem(CONST_SLOT_BACKPACK)
	local quiver = companion:getSlotItem(CONST_SLOT_RIGHT)
	for _, item in ipairs(bag or {}) do
		local target = item.quiver and quiver or backpack
		if target and target:isContainer() then
			pack(companion, target, item.id, item.count)
		end
	end
	return true
end

local function hired(args)
	local companion = Player(args.id or 0)
	if not companion or not Agent.isControlled(companion:getId()) then
		return nil, "that companion is not in the world"
	end
	return companion
end

function AgentWorldCommands.supply(args)
	local companion, problem = hired(args)
	if not companion then
		return nil, problem
	end
	return supply(companion, args.bag)
end

-- A bigger bag takes the place of the one on the back, with everything that was in it.
local function repack(player, id)
	local old, kind = player:getSlotItem(CONST_SLOT_BACKPACK), ItemType(id)
	if not old or not old:isContainer() or old:getCapacity() >= kind:getCapacity() or player:getFreeCapacity() < kind:getWeight(1) then
		return
	end
	local new = Game.createItem(id, 1)
	for index = old:getSize() - 1, 0, -1 do
		old:getItem(index):moveTo(new)
	end
	-- Nothing gets lost: the old one goes only when it is empty.
	if old:getSize() > 0 then
		for index = new:getSize() - 1, 0, -1 do
			new:getItem(index):moveTo(old)
		end
		return
	end
	old:remove()
	if player:addItemEx(new, false, CONST_SLOT_BACKPACK) ~= RETURNVALUE_NOERROR then
		player:addItemEx(new, true)
	end
end

-- A synthetic player that lost its things gets them back: only what is missing.
function AgentWorldCommands.provide(args)
	local player, problem = hired(args)
	if not player then
		return nil, problem
	end
	protect(player)
	if args.gear and args.gear.backpack then
		repack(player, args.gear.backpack)
	end
	for name, id in pairs(args.gear or {}) do
		local slot = GEAR_SLOTS[name]
		if slot and not player:getSlotItem(slot) and player:getFreeCapacity() >= ItemType(id):getWeight(1) then
			player:addItem(id, 1, false, 1, slot)
		end
	end
	return supply(player, args.bag)
end

-- Hired companions and who hired them: player ids. Outlives a new version of this file.
AgentCompanions = AgentCompanions or {}

-- The closest free tile that is in sight. Whoever is surrounded has none beside them, and
-- needs their companions the most. It has to be a tile the leader could stand on, so not in a
-- house that is closed to them.
local NEAR = 5
local function besideOrNear(leader, centre)
	for radius = 1, NEAR do
		for dx = -radius, radius do
			for dy = -radius, radius do
				if math.max(math.abs(dx), math.abs(dy)) == radius then
					local spot = Position(centre.x + dx, centre.y + dy, centre.z)
					local tile = Tile(spot)
					if tile and tile:getGround() and tile:getCreatureCount() == 0 and tile:queryAdd(leader) == RETURNVALUE_NOERROR and not tile:hasFlag(TILESTATE_FLOORCHANGE) and not tile:hasFlag(TILESTATE_TELEPORT) and centre:isSightClear(spot, true) then
						return spot
					end
				end
			end
		end
	end
	return nil
end

-- Dresses a companion, brings it to the leader and puts both in one party.
function AgentWorldCommands.muster(args)
	local companion, problem = hired(args)
	if not companion then
		return nil, problem
	end
	local leader = Player(args.leader or 0)
	if not leader then
		return nil, "the leader is not in the world"
	end
	AgentCompanions[companion:getId()] = leader:getId()
	protect(companion)
	companion:kv():set("talkaction.potions.flask", true) -- empty flasks would fill the bag until no potion fits
	if args.gear then
		for _, slot in pairs(GEAR_SLOTS) do
			local old = companion:getSlotItem(slot)
			if old then
				old:remove()
			end
		end
		for name, id in pairs(args.gear) do
			if GEAR_SLOTS[name] and id then
				companion:addItem(id, 1, false, 1, GEAR_SLOTS[name])
			end
		end
	end
	supply(companion, args.bag)
	if Features and Features.AutoLoot then
		companion:setFeature(Features.AutoLoot, 0) -- the loot belongs to whoever hired them
	end
	local here, there = companion:getPosition(), leader:getPosition()
	if here.z ~= there.z or here:getDistance(there) > (args.near or 3) then
		local free = besideOrNear(leader, there)
		if free then
			companion:teleportTo(free)
			free:sendMagicEffect(CONST_ME_TELEPORT)
		end
	end
	local party = leader:getParty() or Party(leader)
	-- After the death of its leader a party goes on without them: companions belong to the new one.
	local other = companion:getParty()
	if other and party and other ~= party then
		other:removeMember(companion)
	end
	if party and not companion:getParty() then
		party:addInvite(companion)
		party:addMember(companion)
	end
	if party then
		party:setSharedExperience(true)
	end
	return { party = party ~= nil and companion:getParty() == party }
end

function AgentWorldCommands.where(args)
	local player = Player(args.id or 0)
	if not player then
		return { online = false }
	end
	local pos = player:getPosition()
	return { online = true, x = pos.x, y = pos.y, z = pos.z, level = player:getLevel() }
end

-- Game clients read Latin-1; everything around the game writes UTF-8.
function AgentLatin(text)
	return (text:gsub("[\194\195][\128-\191]", function(pair)
		return string.char(pair:byte(2) + (pair:byte(1) == 195 and 64 or 0))
	end))
end

function AgentWorldCommands.tell(args)
	local player = Player(args.id or 0)
	if player then
		player:sendTextMessage(MESSAGE_EVENT_ADVANCE, AgentLatin(tostring(args.text or "")):sub(1, 250))
	end
	return true
end

local function visit(args)
	local friar, problem = hired(args)
	local player = Player(args.player or 0)
	if not friar or not player then
		return nil, problem or "gone"
	end
	return friar, player
end

-- Puts a friar in sight of a player, a few steps away.
function AgentWorldCommands.approach(args)
	local friar, player = visit(args)
	if not friar then
		return nil, player
	end
	return AgentBlessing.approach(friar, player)
end

function AgentWorldCommands.bless(args)
	local friar, player = visit(args)
	if not friar then
		return nil, player
	end
	return AgentBlessing.bless(friar, player, args.agreed or 0)
end
