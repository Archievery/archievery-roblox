--[[
	XP earned during a round is sent in one batch when the round ends. Players who leave
	mid-round get theirs when they leave, and whatever is left is sent when the server closes.

	Each batch gets one idempotency key. If its outcome is unclear and every unclear part says
	safeToResend, the same batch is sent again once, right away, with that key: the server
	replays what already applied instead of applying it again. That protection lasts only while
	the server still holds the first attempt, so the resend is not delayed or repeated.
]]

local Players = game:GetService("Players")
local ServerScriptService = game:GetService("ServerScriptService")

local Archievery = require(ServerScriptService.Archievery)

local api = Archievery.createKey("ArchieveryMain")

local earned: { [number]: number } = {} -- UserId -> XP not sent yet

-- Call this from your game code.
local function award(player: Player, amount: number)
	earned[player.UserId] = (earned[player.UserId] or 0) + amount
end

-- Sends one batch. A definite failure is logged and the XP stays unsent. An unclear outcome (a
-- timeout, a gateway error) is resent once, right away, with the same key and the very same
-- batch (a map is sent sorted by user id, so its chunks get the same keys).
local function send(batch: { [number]: number }, key: string)
	for attempt = 1, 2 do
		local res = api:batchXp(batch, { idempotencyKey = key })
		-- Over 100 players go in chunks of 100; one chunk can be unclear while others succeed.
		local errors = if res.success then res.data.chunkErrors else { res.error }
		local unclear, safe = false, true
		for _, err in errors do
			if err.ambiguous then
				unclear = true
				safe = safe and err.safeToResend == true
			end
		end
		if not unclear then
			if res.success then
				for _, entry in res.data.results do
					if not entry.applied then
						warn(`XP for {entry.robloxId} not applied: {entry.code} {entry.message}`)
					end
				end
			else
				warn(`Round XP failed ({res.error.code}): {res.error.message}`)
			end
			return
		end
		if not safe or attempt == 2 then
			-- Resending now could award XP twice. Members of unclear chunks have ambiguous = true.
			warn(`Round XP may have applied (idempotencyKey "{key}"): check the members before awarding again.`)
			return
		end
	end
end

local function endRound()
	if next(earned) == nil then
		return
	end
	local batch = earned
	earned = {}
	send(batch, Archievery.newIdempotencyKey())
end

Players.PlayerRemoving:Connect(function(player)
	local amount = earned[player.UserId]
	if amount and amount ~= 0 then
		earned[player.UserId] = nil
		local res = api:addXp(player.UserId, amount)
		if not res.success then
			warn(`XP for {player.Name} failed ({res.error.code}); key {res.idempotencyKey}`)
		end
	end
end)

--[[
The package already waits for requests in flight when the server closes (up to 25 s);
this sends what the last round earned.
]]
game:BindToClose(endRound)

-- Example loop.
while true do
	task.wait(120) --2 minutes
	for _, player in Players:GetPlayers() do
		award(player, 10)
	end
	endRound()
end
