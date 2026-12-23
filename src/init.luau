--!strict
--[[
	Archievery v3 for Roblox game servers.

	Quick start (a Script in ServerScriptService, HTTP requests on):

		local Archievery = require(path.to.Archievery)

		-- A key from the Secrets Store (Game Settings > Security), domain *.archievery.net.
		local api = Archievery.createKey("ArchieveryMain")

		local res = api:addXp(player, 50)
		if res.success then
			print("XP is now", res.data.xp.new) -- XP values are strings
		else
			warn(res.error.code, res.error.message)
			-- res.error.ambiguous: it may have applied. Only if res.error.safeToResend is resending
			-- right away with the same key a safe way to find out (it replays, not applies twice):
			-- api:addXp(player, 50, { idempotencyKey = res.idempotencyKey })
		end

	Every API call yields and returns a Result: { success, data | error, status, attempts,
	replayed, idempotencyKey }. Setup mistakes (bad options, a key in the
	wrong place) throws.

	Settings: Archievery.configure({ verbose = true, cache = false, rateLimit = false, … })
	Docs: README.md, or https://github.com/Archievery/archievery-roblox
]]

local Cache = require("@self/Cache")
local Idempotency = require("@self/Idempotency")
local Keys = require("@self/Keys")
local Settings = require("@self/Settings")
local Shutdown = require("@self/Shutdown")
local Types = require("@self/Types")

export type ApiError = Types.ApiError
export type Result<T> = Types.Result<T>
export type Settings = Types.Settings
export type KeyOptions = Types.KeyOptions
export type CallOptions = Types.CallOptions
export type KeyInfo = Types.KeyInfo
export type ClanInfo = Types.ClanInfo
export type Rank = Types.Rank
export type Medal = Types.Medal
export type MemberListItem = Types.MemberListItem
export type MemberStanding = Types.MemberStanding
export type MemberMedal = Types.MemberMedal
export type MedalHolder = Types.MedalHolder
export type JoinRequest = Types.JoinRequest
export type BlacklistEntry = Types.BlacklistEntry
export type XpResult = Types.XpResult
export type BatchEntry = Types.BatchEntry
export type BatchResult = Types.BatchResult

local Archievery = {}

Archievery.VERSION = "1.0.0"
Archievery.API_VERSION = "v3"

-- Global settings. Merges into earlier calls; unknown settings throw.
function Archievery.configure(settings: Settings)
	Settings.configure(settings)
end

--[[
A secret name, or { secret = name } / { key = "arc_…" | Secret, name?, clanId?, …settings }.
The same name, source and options again returns the same key; a different source or
different options for a name already in use throw.
]]
function Archievery.createKey(options: string | KeyOptions): any
	return Keys.create(options)
end

function Archievery.getKey(name: string): any?
	return Keys.get(name)
end

--[[
Yields until a key with this name is created (by another script), or `timeout` seconds pass (default 30).
Returns nil on timeout.
]]
function Archievery.waitForKey(name: string, timeout: number?): any?
	return Keys.wait(name, timeout)
end

function Archievery.removeKey(name: string): boolean
	return Keys.remove(name)
end

function Archievery.listKeys(): { string }
	return Keys.list()
end

-- A fresh idempotency key, to reuse across retries of one logical write.
function Archievery.newIdempotencyKey(): string
	return Idempotency.generate()
end

-- Forgets cached ranks, medals and key info for every key. Fetches already running won't write back.
function Archievery.clearCache()
	Cache.clear(nil)
	Keys.clearKeyInfo()
end

-- Yields until running and queued calls finish, or `timeout` seconds pass. True when drained.
function Archievery.flush(timeout: number?): boolean
	return Shutdown.flush(timeout)
end

--[[
Removes every key (old handles answer KEY_REMOVED), clears caches and secrets, and wakes
anything waiting on a removed key. Settings and the shared Roblox/clan budgets are kept.
]]
function Archievery.quickClean(): boolean
	Keys.removeAll()
	Cache.clear(nil)
	return true
end

return Archievery
