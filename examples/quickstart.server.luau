--[[
	Archievery quick start, and the Studio smoke test.

	1. Put the Archievery ModuleScript in ServerScriptService.
	2. Game Settings > Security: turn on "Allow HTTP Requests". Under Local Secrets add
	   ArchieveryMain = your arc_… key, domain *.archievery.net.
	3. Put this Script in ServerScriptService and press Play.
]]

local ServerScriptService = game:GetService("ServerScriptService")

local Archievery = require(ServerScriptService.Archievery)

Archievery.configure({ verbose = true }) -- prints every request, retry and cache hit

-- Named after the secret: Archievery.getKey("ArchieveryMain") finds it from other scripts.
local api = Archievery.createKey("ArchieveryMain")

local info = api:getKeyInfo()
if not info.success then
	warn("Archievery:", info.error.code, info.error.message)
	return
end
print(`Key "{info.data.name}" for clan {info.data.clanId}; grants: {table.concat(info.data.grants, ", ")}`)

-- Ranks and medals are cached for the server's lifetime: the second call sends nothing.
local ranks = api:getRanks()
local again = api:getRanks()
if ranks.success and again.success then
	print(`{#ranks.data} ranks; second call sent {again.attempts} request(s)`)
	for _, rank in ranks.data do
		print(` #{rank.position} {rank.name}: {tonumber(rank.xpRequirement)} XP`)
	end
end

-- The same idempotency key twice: the server applies the write once and replays the answer.
local TEST_USER_ID = 1 -- a member of your clan
local key = Archievery.newIdempotencyKey()
local first = api:addXp(TEST_USER_ID, 1, { idempotencyKey = key })
local second = api:addXp(TEST_USER_ID, 1, { idempotencyKey = key })
if first.success then
	print(`XP {first.data.xp.old} -> {first.data.xp.new}; repeat replayed = {second.replayed}`)
else
	warn("addXp:", first.error.code, first.error.message)
end
