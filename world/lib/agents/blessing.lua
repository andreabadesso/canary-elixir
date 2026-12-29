-- What a visiting friar may do: walk up to a player and bless them.
-- The first visit of the day is a gift; the others cost what "!bless" costs.

AgentBlessing = {}

local GIFT_EVERY = 20 * 60 * 60 -- seconds
local REACH = 3
local STEPS_AWAY = 6
local TRIES_PER_RING = 8

local function memory(player)
	return player:kv():scoped("friar")
end

local function missing(player)
	return player:getBlessings(nil, function(owner, id)
		return not owner:hasBlessing(id)
	end)
end

-- What it would take to bless this player now, or nil and the reason not to.
function AgentBlessing.quote(player)
	local wanted = missing(player)
	if #wanted == 0 then
		return nil, "blessed"
	end
	local tile = Tile(player:getPosition())
	local safe = tile and tile:hasFlag(TILESTATE_PROTECTIONZONE)
	if not safe and (player:isPzLocked() or player:getCondition(CONDITION_INFIGHT, CONDITIONID_DEFAULT)) then
		return nil, "fighting"
	end
	local price = 0
	if os.time() - (memory(player):get("gift") or 0) < GIFT_EVERY then
		for _, blessing in ipairs(wanted) do
			price = price + Blessings.getBlessingCost(player:getLevel(), true, blessing.type == Blessings.Types.ENHANCED)
		end
	end
	if price > player:getMoney() + player:getBankBalance() then
		return nil, "poor", price
	end
	return { blessings = wanted, price = price }
end

-- A place in sight of the player from where they can be reached on foot.
local function doorstep(player)
	local center = player:getPosition()
	for far = STEPS_AWAY, 2, -1 do
		for _ = 1, TRIES_PER_RING do
			local along = math.random(-far, far)
			local side = math.random(0, 1) * 2 * far - far
			local spot = math.random(2) == 1 and Position(center.x + along, center.y + side, center.z) or Position(center.x + side, center.y + along, center.z)
			local tile = Tile(spot)
			if tile and tile:isWalkable(false, true, true, true, false) and not tile:getHouse() and player:getPathTo(spot, 0, 0, true, false, STEPS_AWAY * 2) then
				return spot
			end
		end
	end
	local near = player:getClosestFreePosition(center, false)
	return near and near.x > 0 and near or nil
end

function AgentBlessing.approach(friar, player)
	local spot = doorstep(player)
	if not spot then
		return nil, "nowhere to stand"
	end
	friar:setOutfit({ lookType = 57 }) -- a monk's robe
	friar:teleportTo(spot)
	spot:sendMagicEffect(CONST_ME_HOLYAREA)
	return true
end

-- Never charges more than the player agreed to.
function AgentBlessing.bless(friar, player, agreed)
	local from, to = friar:getPosition(), player:getPosition()
	if from.z ~= to.z or from:getDistance(to) > REACH then
		return nil, "far"
	end
	local quote, problem = AgentBlessing.quote(player)
	if not quote then
		return nil, problem
	end
	if quote.price > agreed then
		return nil, "dearer"
	end
	if quote.price == 0 then
		memory(player):set("gift", os.time())
	elseif not player:removeMoneyBank(quote.price) then
		return nil, "poor"
	end
	for _, blessing in ipairs(quote.blessings) do
		player:addBlessing(blessing.id, 1)
	end
	player:sendBlessStatus()
	from:sendDistanceEffect(to, CONST_ANI_HOLY)
	to:sendMagicEffect(CONST_ME_HOLYAREA)
	return { given = #quote.blessings, price = quote.price }
end
