-- Connects the world to the agent gateway (see /gateway). Every tick sends what
-- the controlled characters perceived and receives the orders to carry out.
-- No player object survives a tick: everything is resolved again by id.

dofile(DATA_DIRECTORY .. "/lib/agents/json.lua")
dofile(DATA_DIRECTORY .. "/lib/agents/senses.lua")
dofile(DATA_DIRECTORY .. "/lib/agents/commands.lua")
dofile(DATA_DIRECTORY .. "/lib/agents/blessing.lua")
dofile(DATA_DIRECTORY .. "/lib/agents/god.lua")

local TICK_MS = 100
local STATE_EVERY_MS = 200
local MAX_IN_FLIGHT = 3
local REQUEST_TIMEOUT_MS = 5000
local RETRY_MS = 2000
-- Agents without a gateway would stand still wherever they were: log them out.
local ORPHAN_AFTER_MS = 60 * 1000

local GATEWAY = os.getenv("AGENTS_GATEWAY_URL") or "http://127.0.0.1:8750"
local KEY_FILE = os.getenv("AGENTS_BRIDGE_KEY_FILE") or "../.secrets/bridge.key"

local function readKey()
	local file = io.open(KEY_FILE, "r")
	if not file then
		return nil
	end
	local key = file:read("*l")
	file:close()
	return key
end

local key = readKey()

-- A new version of this file runs in the same world (see publish.lua): the old
-- loop notices the new epoch and stops, and the new one goes on from this link.
AgentBridge = AgentBridge or { epoch = 0, controlled = {} }
AgentBridge.epoch = AgentBridge.epoch + 1
local epoch = AgentBridge.epoch
local controlled = AgentBridge.controlled -- [playerId] = name
local link = AgentBridge.link
	or {
		running = false,
		inFlight = {},
		results = {},
		calls = {}, -- what players asked of the gateway
		called = {}, -- when each player last asked for a party
		pausedUntil = 0,
		lastState = 0,
		lastContact = systemTime(),
		hello = true,
	}
AgentBridge.link = link

local function run(command)
	local args = command.args or {}
	local handler, target
	if command.player then
		handler = AgentCommands[command.op]
		target = Player(command.player)
		if not target or not controlled[command.player] then
			return nil, "character is not in the world"
		end
	else
		handler = AgentWorldCommands[command.op]
	end
	if not handler then
		return nil, "unknown order"
	end
	if target then
		return handler(target, args)
	end
	local data, problem = handler(args)
	if data and command.op == "spawn" then
		controlled[data.id] = args.name
	end
	return data, problem
end

local function execute(command)
	local ok, data, problem = pcall(run, command)
	if not ok then
		logger.error("[AgentBridge] order {} failed: {}", tostring(command.op), tostring(data))
		data, problem = nil, "internal error"
	end
	if data == nil or data == false then
		link.results[#link.results + 1] = { id = command.id, ok = false, error = problem or "not possible" }
	else
		link.results[#link.results + 1] = { id = command.id, ok = true, data = data }
	end
end

-- Whether the gateway has been silent for too long to ask it for something.
local function isAway()
	return systemTime() - link.lastContact > RETRY_MS * 3
end

-- What players asked for goes again with the next request when one fails. After a while
-- they are told instead: nobody wants a party minutes later.
local function giveBack(calls)
	local away = isAway()
	for i = #calls, 1, -1 do
		if away then
			local player = Player(calls[i].id)
			if player then
				player:sendTextMessage(MESSAGE_EVENT_ADVANCE, AgentLatin("O serviço dos personagens está fora do ar agora. Tente de novo daqui a pouco."))
			end
		else
			table.insert(link.calls, 1, calls[i])
		end
	end
end

local function receive()
	while link.inFlight[1] do
		local request = link.inFlight[1]
		local status, body = HttpClient.result(request.id)
		if not status then
			return
		end
		table.remove(link.inFlight, 1)
		if status == 200 then
			link.lastContact = systemTime()
			local reply = Json.decode(body)
			for _, command in ipairs(reply and reply.commands or {}) do
				execute(command)
			end
			if reply and reply.hello then
				link.hello = true -- the gateway restarted and knows nothing about us
			end
		else
			link.pausedUntil = systemTime() + RETRY_MS
			giveBack(request.calls or {}) -- none when asked before a reload
		end
	end
end

local function send()
	local now = systemTime()
	if #link.inFlight >= MAX_IN_FLIGHT or now < link.pausedUntil then
		return
	end
	local body = { key = key, events = Json.array(), results = Json.array(link.results), hello = link.hello or nil }
	for _, event in ipairs(Agent.drain(500)) do
		body.events[#body.events + 1] = event
	end
	local gone = Json.array()
	for id in pairs(controlled) do
		if not Player(id) or not Agent.isControlled(id) then
			controlled[id] = nil
			gone[#gone + 1] = id
		end
	end
	body.gone = gone
	if now - link.lastState >= STATE_EVERY_MS then
		link.lastState = now
		local states = Json.array()
		for id in pairs(controlled) do
			states[#states + 1] = AgentSenses.state(Player(id))
		end
		body.states = states
	end
	local calls = link.calls
	if #calls > 0 then
		body.calls = calls
		link.calls = {}
	end
	link.results = {}
	link.hello = false
	local id = HttpClient.request("POST", GATEWAY .. "/bridge", Json.encode(body), REQUEST_TIMEOUT_MS)
	if id then
		link.inFlight[#link.inFlight + 1] = { id = id, calls = calls }
	else
		giveBack(calls)
	end
end

local function releaseOrphans()
	if systemTime() - link.lastContact < ORPHAN_AFTER_MS then
		return
	end
	for id in pairs(controlled) do
		if Player(id) then
			Agent.stop(id)
			Agent.despawn(id, false)
		end
	end
end

local function tick(myEpoch)
	if myEpoch ~= AgentBridge.epoch then
		return
	end
	addEvent(tick, TICK_MS, myEpoch)
	receive()
	send()
	releaseOrphans()
end

local startup = GlobalEvent("AgentBridgeStartup")

function startup.onStartup()
	if not key then
		logger.warn("[AgentBridge] {} is missing: agents are disabled", KEY_FILE)
		return true
	end
	logger.info("[AgentBridge] talking to {}", GATEWAY)
	link.running = true
	tick(epoch)
	return true
end

startup:register()

if link.running then
	addEvent(tick, 0, epoch) -- the world is already up: nobody will call onStartup
end

-- Other scripts hand over what a player asked for. False: nobody is listening.
function AgentBridge.ask(op, player, details)
	if not key or isAway() then
		return false
	end
	local pos = player:getPosition()
	local call = { op = op, id = player:getId(), name = player:getName(), level = player:getLevel(), vocation = player:getVocation():getName(), pos = { x = pos.x, y = pos.y, z = pos.z } }
	for name, value in pairs(details or {}) do
		call[name] = value
	end
	link.calls[#link.calls + 1] = call
	return true
end

-- "!party": companions fill the vocations missing in the player's party.
local CALL_EVERY = 3 -- seconds
local party = TalkAction("!party")

function party.onSay(player, words, param)
	local now = os.time()
	if now - (link.called[player:getGuid()] or 0) < CALL_EVERY then
		return true
	end
	link.called[player:getGuid()] = now
	if isAway() then
		player:sendTextMessage(MESSAGE_EVENT_ADVANCE, AgentLatin("[Party] Os companheiros estão fora do ar agora. Tente de novo daqui a pouco."))
		return true
	end
	local pos = player:getPosition()
	local members = Json.array()
	local group = player:getParty()
	if group then
		local all = group:getMembers()
		all[#all + 1] = group:getLeader()
		for _, member in ipairs(all) do
			if member ~= player then
				members[#members + 1] = { id = member:getId(), name = member:getName(), vocation = member:getVocation():getName(), level = member:getLevel() }
			end
		end
	end
	link.calls[#link.calls + 1] = {
		op = "party",
		wish = param:lower():trim(),
		id = player:getId(),
		name = player:getName(),
		level = player:getLevel(),
		vocation = player:getVocation():getName(),
		pos = { x = pos.x, y = pos.y, z = pos.z },
		members = members,
	}
	return true
end

party:separator(" ")
party:groupType("normal")
party:register()

-- The person watching their own character talks to the agent playing it.
local ask = TalkAction("!claude", "!ai")

function ask.onSay(player, words, param)
	if not Agent.isControlled(player:getId()) then
		player:sendCancelMessage("No agent is playing this character.")
		return true
	end
	if param == "" then
		player:sendTextMessage(MESSAGE_EVENT_ADVANCE, "Usage: !claude <message>. The agent playing this character will read it.")
		return true
	end
	player:sendTextMessage(MESSAGE_EVENT_ADVANCE, "[You -> Claude] " .. param)
	Agent.tell(player:getId(), param)
	return true
end

ask:separator(" ")
ask:groupType("normal")
ask:register()

-- Party members carry a mark that lifts the secure mode, so the area spells of
-- companions would hurt whoever hired them.
local function playerBehind(creature)
	if not creature then
		return nil
	end
	local master = creature:getMaster()
	return creature:getPlayer() or (master and master:getPlayer())
end

local friendlyFire = EventCallback("AgentsPartyFriendlyFire")

-- The engine reads the result as a boolean: every number, error codes included, allows the hit.
function friendlyFire.creatureOnTargetCombat(creature, target)
	local victim = playerBehind(target)
	if not victim then
		return true
	end
	local attacker = playerBehind(creature)
	if not attacker or attacker == victim or not (Agent.isControlled(attacker:getId()) or Agent.isControlled(victim:getId())) then
		return true
	end
	local party = attacker:getParty()
	return not party or party ~= victim:getParty()
end

friendlyFire:register()

-- Companions never stand in the way of whoever hired them: walking into one
-- swaps the two, which is the only way out of a narrow passage.
local giveWay = EventCallback("AgentsGiveWay")

function giveWay.playerOnWalk(player, direction)
	local here = player:getPosition()
	local ahead = player:getPosition()
	ahead:getNextPosition(direction)
	local tile = Tile(ahead)
	for _, creature in ipairs(tile and tile:getCreatures() or {}) do
		if AgentCompanions[creature:getId()] == player:getId() then
			creature:teleportTo(here, true)
		end
	end
	return true
end

giveWay:register()

-- The game client refuses to walk into players it was told to be solid, and it
-- is told so again whenever one comes into view.
local WALKTHROUGH = 0x92
local SIGHT = { x = 9, y = 7 }
local clearWay = GlobalEvent("AgentsClearWay")

function clearWay.onThink()
	for companionId, leaderId in pairs(AgentCompanions) do
		local companion, leader = Player(companionId), Player(leaderId)
		if not companion then
			AgentCompanions[companionId] = nil
		elseif leader then
			local a, b = companion:getPosition(), leader:getPosition()
			if a.z == b.z and math.abs(a.x - b.x) <= SIGHT.x and math.abs(a.y - b.y) <= SIGHT.y then
				local message = NetworkMessage()
				message:addByte(WALKTHROUGH)
				message:addU32(companionId)
				message:addByte(0)
				message:sendToPlayer(leader)
			end
		end
	end
	return true
end

clearWay:interval(400)
clearWay:register()
