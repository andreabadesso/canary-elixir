-- What the owner of the server may do to anybody in the world. The gateway only
-- takes these orders from inside the machine: see gateway/src/god.ts.

local function somebody(name)
	local player = Player(tostring(name or ""))
	if not player then
		return nil, "nobody with that name is in the world"
	end
	return player
end

-- To another player (toPlayer) or to a place (x, y, z).
function AgentWorldCommands.teleport(args)
	local player, problem = somebody(args.player)
	if not player then
		return nil, problem
	end
	local there
	if args.toPlayer then
		local other, missing = somebody(args.toPlayer)
		if not other then
			return nil, missing
		end
		there = other:getPosition()
	else
		there = Position(args.x or 0, args.y or 0, args.z or 0)
	end
	local free = player:getClosestFreePosition(there, false)
	if not free or free.x == 0 then
		return nil, "there is no free tile there"
	end
	local before = player:getPosition()
	if not player:teleportTo(free) then
		return nil, "the game refused that tile"
	end
	before:sendMagicEffect(CONST_ME_POFF)
	free:sendMagicEffect(CONST_ME_TELEPORT)
	return { x = free.x, y = free.y, z = free.z }
end

function AgentWorldCommands.heal(args)
	local player, problem = somebody(args.player)
	if not player then
		return nil, problem
	end
	player:addHealth(player:getMaxHealth())
	player:addMana(player:getMaxMana())
	for _, condition in ipairs({ CONDITION_POISON, CONDITION_FIRE, CONDITION_ENERGY, CONDITION_BLEEDING, CONDITION_CURSED, CONDITION_PARALYZE }) do
		player:removeCondition(condition)
	end
	player:getPosition():sendMagicEffect(CONST_ME_MAGIC_BLUE)
	return { hp = player:getHealth(), mana = player:getMana() }
end

function AgentWorldCommands.give(args)
	local player, problem = somebody(args.player)
	if not player then
		return nil, problem
	end
	local wanted = args.count or 1
	-- Some things change id on their way into a bag, such as an amulet that only runs out while worn.
	local kind = ItemType(args.item)
	local inBag = kind:getTransformDeEquipId()
	local function carried()
		return player:getItemCount(kind:getId()) + (inBag > 0 and player:getItemCount(inBag) or 0)
	end
	local before = carried()
	-- Only into the bags: nothing is left on the ground for others to pick up.
	player:addItem(args.item, wanted, false)
	-- For more than one item addItem answers with a table even when nothing fits, so count instead.
	local given = carried() - before
	if given < wanted then
		return nil, ("it does not fit: only %d of %d were given, no room or no capacity"):format(given, wanted)
	end
	player:getPosition():sendMagicEffect(CONST_ME_GIFT_WRAPS)
	return true
end
