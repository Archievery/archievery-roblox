--!strict

local Types = require("./Types")

type Resolved = Types.Resolved

local Settings = {}

Settings.DEFAULT_BASE_URL = "https://v3.archievery.net/v3"

local KEY_SCOPED = {
	verbose = true,
	cache = true,
	idempotency = true,
	baseUrl = true,
	timeout = true,
	deadline = true,
	retries = true,
	rateLimit = true,
}

local GLOBAL_ONLY = {
	robloxPerMinute = true,
	requestsPerClan = true,
	memberWritesPerClan = true,
	maxConcurrent = true,
	shutdown = true,
}

local function defaults(): Resolved
	return {
		verbose = false,
		cache = true,
		idempotency = true,
		baseUrl = Settings.DEFAULT_BASE_URL,
		timeout = { read = 30, write = 95 },
		deadline = { read = 60, write = 150 },
		retries = {
			enabled = true,
			maxAttempts = 4,
			baseDelay = 0.5,
			maxDelay = 15,
			maxRetryAfter = 60,
			inProgressWindow = 105,
		},
		rateLimit = {
			enabled = true,
			requestsPerKey = 600,
			memberWritesPerKey = 3000,
			maxWait = 60,
		},
		robloxPerMinute = 400,
		requestsPerClan = 1200,
		memberWritesPerClan = 6000,
		maxConcurrent = 8,
		shutdown = { bindToClose = true, drainTimeout = 25 },
	}
end

export type Partial = { [string]: any }

local globalOverrides: Partial = {}
local version = 0

local function fail(message: string, level: number?): never
	error("Archievery: " .. message, (level or 1) + 1)
end

local function isFiniteNumber(value: any): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function isInteger(value: any): boolean
	return isFiniteNumber(value) and math.floor(value) == value
end

local function checkNumber(name: string, value: any, min: number, max: number, integer: boolean)
	if integer then
		if not isInteger(value) then
			fail(`{name} must be a whole number, got {typeof(value)} {tostring(value)}`, 4)
		end
	elseif not isFiniteNumber(value) then
		fail(`{name} must be a number, got {typeof(value)} {tostring(value)}`, 4)
	end
	if value < min or value > max then
		fail(`{name} must be between {min} and {max}, got {value}`, 4)
	end
end

local function checkBoolean(name: string, value: any)
	if type(value) ~= "boolean" then
		fail(`{name} must be true or false, got {typeof(value)}`, 4)
	end
end

local function checkFields(name: string, value: { [any]: any }, allowed: { [string]: boolean })
	for field in value do
		if type(field) ~= "string" or not allowed[field] then
			fail(`unknown field {tostring(field)} in {name}`, 4)
		end
	end
end

local function perKind(name: string, value: any, min: number, max: number, integer: boolean): Partial
	if type(value) == "number" then
		checkNumber(name, value, min, max, integer)
		return { read = value, write = value }
	elseif type(value) == "table" then
		checkFields(name, value, { read = true, write = true })
		local out = {}
		if value.read ~= nil then
			checkNumber(name .. ".read", value.read, min, max, integer)
			out.read = value.read
		end
		if value.write ~= nil then
			checkNumber(name .. ".write", value.write, min, max, integer)
			out.write = value.write
		end
		return out
	end
	return fail(`{name} must be a number or {"{ read = …, write = … }"}, got {typeof(value)}`, 3)
end

local function retries(value: any): Partial
	if type(value) == "boolean" then
		return { enabled = value }
	elseif type(value) ~= "table" then
		return fail(`retries must be true, false or a table, got {typeof(value)}`, 3)
	end
	checkFields("retries", value, {
		maxAttempts = true,
		baseDelay = true,
		maxDelay = true,
		maxRetryAfter = true,
		inProgressWindow = true,
	})
	local out: Partial = { enabled = true }
	if value.maxAttempts ~= nil then
		checkNumber("retries.maxAttempts", value.maxAttempts, 1, 20, true)
		out.maxAttempts = value.maxAttempts
	end
	if value.baseDelay ~= nil then
		checkNumber("retries.baseDelay", value.baseDelay, 0, 60, false)
		out.baseDelay = value.baseDelay
	end
	if value.maxDelay ~= nil then
		checkNumber("retries.maxDelay", value.maxDelay, 0, 300, false)
		out.maxDelay = value.maxDelay
	end
	if value.maxRetryAfter ~= nil then
		checkNumber("retries.maxRetryAfter", value.maxRetryAfter, 0, 300, false)
		out.maxRetryAfter = value.maxRetryAfter
	end
	if value.inProgressWindow ~= nil then
		checkNumber("retries.inProgressWindow", value.inProgressWindow, 1, 114, false)
		out.inProgressWindow = value.inProgressWindow
	end
	return out
end

local function rateLimit(value: any): Partial
	if type(value) == "boolean" then
		return { enabled = value }
	elseif type(value) ~= "table" then
		return fail(`rateLimit must be true, false or a table, got {typeof(value)}`, 3)
	end
	checkFields("rateLimit", value, { requestsPerKey = true, memberWritesPerKey = true, maxWait = true })
	local out: Partial = { enabled = true }
	if value.requestsPerKey ~= nil then
		checkNumber("rateLimit.requestsPerKey", value.requestsPerKey, 1, 100000, true)
		out.requestsPerKey = value.requestsPerKey
	end
	if value.memberWritesPerKey ~= nil then
		checkNumber("rateLimit.memberWritesPerKey", value.memberWritesPerKey, 1, 1000000, true)
		out.memberWritesPerKey = value.memberWritesPerKey
	end
	if value.maxWait ~= nil then
		checkNumber("rateLimit.maxWait", value.maxWait, 0, 3600, false)
		out.maxWait = value.maxWait
	end
	return out
end

local function baseUrl(value: any): string
	if type(value) ~= "string" then
		return fail(`baseUrl must be a string, got {typeof(value)}`, 3)
	end
	if not (string.match(value, "^https://[^%s]+$") or string.match(value, "^http://[^%s]+$")) then
		return fail("baseUrl must start with https:// (or http://) and contain no spaces", 3)
	end
	return (string.gsub(value, "/+$", ""))
end

local function normalise(name: string, value: any): any
	if name == "verbose" or name == "cache" or name == "idempotency" then
		checkBoolean(name, value)
		return value
	elseif name == "baseUrl" then
		return baseUrl(value)
	elseif name == "timeout" then
		return perKind("timeout", value, 1, 110, true)
	elseif name == "deadline" then
		return perKind("deadline", value, 1, 3600, false)
	elseif name == "retries" then
		return retries(value)
	elseif name == "rateLimit" then
		return rateLimit(value)
	elseif name == "robloxPerMinute" then
		checkNumber(name, value, 1, 500, true)
		return value
	elseif name == "requestsPerClan" or name == "memberWritesPerClan" then
		checkNumber(name, value, 1, 1000000, true)
		return value
	elseif name == "maxConcurrent" then
		checkNumber(name, value, 1, 64, true)
		return value
	elseif name == "shutdown" then
		if type(value) ~= "table" then
			return fail(`shutdown must be a table, got {typeof(value)}`, 3)
		end
		checkFields("shutdown", value, { bindToClose = true, drainTimeout = true })
		local out: Partial = {}
		if value.bindToClose ~= nil then
			checkBoolean("shutdown.bindToClose", value.bindToClose)
			out.bindToClose = value.bindToClose
		end
		if value.drainTimeout ~= nil then
			checkNumber("shutdown.drainTimeout", value.drainTimeout, 0, 29, false)
			out.drainTimeout = value.drainTimeout
		end
		return out
	end
	return fail(`unknown setting {name}`, 3)
end

local function mergeInto(target: Partial, overrides: Partial)
	for name, value in overrides do
		if type(value) == "table" then
			local existing = target[name]
			local merged = if type(existing) == "table" then table.clone(existing) else {}
			for field, fieldValue in value do
				merged[field] = fieldValue
			end
			target[name] = merged
		else
			target[name] = value
		end
	end
end

function Settings.configure(settings: any)
	if type(settings) ~= "table" then
		fail(`configure expects a table, got {typeof(settings)}`, 2)
	end
	local normalised: Partial = {}
	for name, value in settings do
		if type(name) ~= "string" or not (KEY_SCOPED[name] or GLOBAL_ONLY[name]) then
			fail(`unknown setting {tostring(name)}`, 2)
		end
		normalised[name] = normalise(name, value)
	end
	mergeInto(globalOverrides, normalised)
	version += 1
end

function Settings.keyOverrides(options: { [string]: any }): Partial
	local out: Partial = {}
	for name, value in options do
		if GLOBAL_ONLY[name] then
			fail(`{name} is a global setting: set it with Archievery.configure()`, 3)
		elseif KEY_SCOPED[name] then
			out[name] = normalise(name, value)
		end
	end
	return out
end

function Settings.isKeyScoped(name: string): boolean
	return KEY_SCOPED[name] == true
end

function Settings.isGlobalOnly(name: string): boolean
	return GLOBAL_ONLY[name] == true
end

function Settings.callOverrides(options: { [string]: any }): (Partial?, string?)
	local out: Partial = {}
	local ok, err = pcall(function()
		if options.timeout ~= nil then
			if type(options.timeout) ~= "number" then
				fail("timeout must be a whole number of seconds")
			end
			out.timeout = normalise("timeout", options.timeout)
		end
		if options.deadline ~= nil then
			if type(options.deadline) ~= "number" then
				fail("deadline must be a number of seconds")
			end
			out.deadline = normalise("deadline", options.deadline)
		end
		if options.retries ~= nil then
			out.retries = normalise("retries", options.retries)
		end
	end)
	if not ok then
		local message = tostring(err)
		message = string.gsub(message, "^.-Archievery: ", "") :: string
		return nil, message
	end
	return out, nil
end

function Settings.resolve(keyOverrides: Partial?, callOverrides: Partial?): Resolved
	local merged: Partial = defaults() :: any
	mergeInto(merged, globalOverrides)
	if keyOverrides then
		mergeInto(merged, keyOverrides)
	end
	if callOverrides then
		mergeInto(merged, callOverrides)
	end
	return merged :: any
end

function Settings.global(): Resolved
	return Settings.resolve(nil, nil)
end

function Settings.version(): number
	return version
end

return Settings
