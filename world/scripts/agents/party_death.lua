-- A person who dies comes back as the same creature and keeps the party. A character
-- played by the server comes back as a new one: the dead one would stay on the list,
-- take a share of the experience, and end the sharing for everybody once it is too far
-- away or too low in level.
local death = CreatureEvent("AgentPartyDeath")

function death.onDeath(player)
	if not Agent.isControlled(player:getId()) then
		return true
	end
	local party = player:getParty()
	if party then
		party:removeMember(player)
	end
	return true
end

death:register()
