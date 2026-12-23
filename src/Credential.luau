--!strict

local Flight = require("./Flight")
local Log = require("./Log")
local Platform = require("./Platform")
local Result = require("./Result")
local Types = require("./Types")

type ApiError = Types.ApiError

local Credential = {}

local RETRY_EVERY = 10
local ROUND_TRIES = 2
local ROUND_GAP = 1

export type Credential = {
	kind: "secret" | "raw",
	secretName: string?,
	header: any?, -- string or Secret, ready for the Authorization header
	raw: any?, -- the raw key (string or Secret), kept only to compare sources
	resolving: Flight.Flight?,
	nextRetryAt: number,
	triedAtCreate: boolean,
}

local KEY_PATTERN = "^arc_[%w_%-]+$"
local KEY_LENGTH = 47

function Credential.looksLikeKey(value: any): boolean
	return type(value) == "string" and string.sub(value, 1, 4) == "arc_"
end

function Credential.isWellFormedKey(value: string): boolean
	return #value == KEY_LENGTH and string.match(value, KEY_PATTERN) ~= nil
end

function Credential.fromRaw(value: any): Credential
	local platform = Platform.get()
	return {
		kind = "raw",
		secretName = nil,
		header = platform.withBearer(value),
		raw = value,
		resolving = nil,
		nextRetryAt = 0,
		triedAtCreate = true,
	}
end

function Credential.fromSecret(name: string): Credential
	local credential: Credential = {
		kind = "secret",
		secretName = name,
		header = nil,
		raw = nil,
		resolving = nil,
		nextRetryAt = 0,
		triedAtCreate = false,
	}
	local platform = Platform.get()
	local ok, secret = pcall(platform.getSecret, name)
	if ok and secret ~= nil then
		credential.header = platform.withBearer(secret)
	end
	credential.triedAtCreate = true
	return credential
end

local function notFound(name: string): ApiError
	return Result.localError(
		"SECRET_NOT_FOUND",
		`Can't read the secret "{name}". In Studio, add it under Game Settings > Security > Local Secrets; `
			.. "live servers and Team Test use the experience's secrets from the Creator Hub. "
			.. "Its domain must be *.archievery.net, and servers read secrets when they start: restart after changing one."
	)
end

function Credential.authorization(credential: Credential, keyName: string): (any?, ApiError?)
	if credential.header ~= nil then
		return credential.header, nil
	end
	local name = credential.secretName or "?"
	local platform = Platform.get()

	local waiting = credential.resolving
	if waiting and Flight.isStale(waiting) then
		credential.resolving = nil
		waiting = nil
	end
	if waiting then
		local outcome = Flight.wait(waiting, math.huge)
		if credential.header ~= nil then
			return credential.header, nil
		end
		if outcome == "stale" then
			if credential.resolving == waiting then
				credential.resolving = nil
			end
			return Credential.authorization(credential, keyName)
		end
		return nil, notFound(name)
	end

	if platform.clock() < credential.nextRetryAt then
		return nil, notFound(name)
	end

	local flight = Flight.start(platform.clock() + ROUND_TRIES * ROUND_GAP + 10)
	credential.resolving = flight
	for try = 1, ROUND_TRIES do
		local ok, secret = pcall(platform.getSecret, name)
		if ok and secret ~= nil and credential.secretName ~= nil then
			credential.header = platform.withBearer(secret)
			break
		end
		if credential.secretName == nil then
			break -- cleared (removeKey / quickClean)
		end
		if try < ROUND_TRIES then
			platform.wait(ROUND_GAP)
		end
	end
	if credential.resolving == flight then
		credential.resolving = nil
	end
	Flight.finish(flight, credential.header ~= nil, nil)

	if credential.header ~= nil then
		return credential.header, nil
	end
	credential.nextRetryAt = platform.clock() + RETRY_EVERY
	local err = notFound(name)
	Log.warnOnce(keyName, "SECRET_NOT_FOUND", err.message)
	return nil, err
end

-- Forgets the secret (quickClean / removeKey).
function Credential.clear(credential: Credential)
	credential.header = nil
	credential.raw = nil
	credential.secretName = nil
	credential.nextRetryAt = math.huge
end

return Credential
