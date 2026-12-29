-- "!bencao": a friar comes to wherever the player is and blesses them.

local CALL_EVERY = 5 -- seconds
AgentFriarCalls = AgentFriarCalls or {} -- a new version of this file does not forgive anybody
local lastCall = AgentFriarCalls

local REASONS = {
	blessed = "Você já está com todas as bênçãos.",
	fighting = "O frade não entra em briga. Saia da batalha e chame de novo.",
}

local function tell(player, text)
	player:sendTextMessage(MESSAGE_EVENT_ADVANCE, AgentLatin("[Frade] " .. text))
end

-- Words arrive as the game client writes them: in Latin-1.
local call = TalkAction("!bencao", AgentLatin("!bênção"), "!frade")

function call.onSay(player, words, param)
	local now = os.time()
	if now - (lastCall[player:getGuid()] or 0) < CALL_EVERY then
		return true
	end
	lastCall[player:getGuid()] = now
	local quote, problem, price = AgentBlessing.quote(player)
	if problem == "poor" then
		tell(player, ("A bênção de graça de hoje já foi. Outra custa %d gold, e você não tem isso na mochila nem no banco."):format(price))
	elseif not quote then
		tell(player, REASONS[problem])
	elseif quote.price > 0 and param:lower():trim() ~= "sim" then
		tell(player, ("A bênção de graça de hoje já foi. Outra custa %d gold. Para pagar, digite: !bencao sim"):format(quote.price))
	elseif not AgentBridge.ask("bless", player, { price = quote.price }) then
		tell(player, "O frade está fora do ar agora. Use !bless, que funciona na hora.")
	end
	return true
end

call:separator(" ")
call:groupType("normal")
call:register()

-- Whoever comes back from the dead learns that somebody can help.
local reminder = CreatureEvent("FriarReminder")

function reminder.onLogin(player)
	if player:getLevel() > Blessings.Config.AdventurerBlessingLevel and #player:getBlessings() == 0 then
		tell(player, "Você está sem bênção: se morrer, perde mais experiência e pode perder itens. Digite !bencao e eu vou até você.")
	end
	return true
end

reminder:register()
