--!strict

local Flight = require("./Flight")
local Platform = require("./Platform")
local Result = require("./Result")
local Types = require("./Types")

type Result<T> = Types.Result<T>
type Flight = Flight.Flight

local Cache = {}

type Entry = {
	generation: number,
	values: { [string]: any },
	flights: { [string]: Flight },
}

local entries: { [string]: Entry } = {}

function Cache.deepCopy<T>(value: T): T
	if type(value) ~= "table" then
		return value :: any
	end
	local copy = {}
	for k, v in value :: any do
		copy[Cache.deepCopy(k)] = Cache.deepCopy(v)
	end
	return copy :: any
end

local function entryFor(clanId: string): Entry
	local id = string.lower(clanId)
	local entry = entries[id]
	if entry == nil then
		entry = { generation = 0, values = {}, flights = {} }
		entries[id] = entry
	end
	return entry :: Entry
end

local function fromCache<T>(value: any): Result<T>
	return Result.ok(Cache.deepCopy(value), { status = 200, attempts = 0 })
end

local function safeFetch<T>(fetch: () -> Result<T>): Result<T>
	local ok, result = pcall(fetch)
	if ok then
		return result
	end
	return Result.fail(Result.localError("HTTP_ERROR", `unexpected error: {tostring(result)}`))
end

-- A fetch that may write back, if nothing cleared the cache meanwhile.
local function fetchAndStore<T>(entry: Entry, kind: string, fetch: () -> Result<T>): Result<T>
	local generation = entry.generation
	local result = safeFetch(fetch)
	if result.success and entry.generation == generation then
		entry.values[kind] = Cache.deepCopy(result.data)
	end
	return result
end

export type GetOptions = {
	enabled: boolean,
	refresh: boolean,
	onHit: (() -> ())?,
	giveUpAt: number?,
	leaseUntil: number?,
}

function Cache.get<T>(clanId: string, kind: string, options: GetOptions, fetch: () -> Result<T>): Result<T>
	if not options.enabled then
		return safeFetch(fetch)
	end
	local platform = Platform.get()
	local entry = entryFor(clanId)

	if not options.refresh and entry.values[kind] ~= nil then
		if options.onHit then
			options.onHit()
		end
		return fromCache(entry.values[kind])
	end

	local flight = entry.flights[kind]
	if flight and Flight.isStale(flight) then
		entry.flights[kind] = nil
		flight = nil
	end
	if flight then
		local outcome = Flight.wait(flight, options.giveUpAt or math.huge)
		if outcome == "done" and flight.ok then
			return fromCache(flight.value)
		elseif outcome == "timeout" then
			return Result.fail(
				Result.localError("DEADLINE_EXCEEDED", `ran out of time waiting for another call's GET /{kind}`)
			)
		elseif outcome == "stale" then
			if entry.flights[kind] == flight then
				entry.flights[kind] = nil
			end
			return Cache.get(clanId, kind, options, fetch)
		end
		return fetchAndStore(entry, kind, fetch)
	end

	local mine = Flight.start(options.leaseUntil or platform.clock() + 120)
	entry.flights[kind] = mine
	local generation = entry.generation
	local result = safeFetch(fetch)
	if entry.flights[kind] == mine then
		entry.flights[kind] = nil
	end
	local value = nil
	if result.success then
		value = Cache.deepCopy(result.data)
		if entry.generation == generation then
			entry.values[kind] = value
		end
	end
	Flight.finish(mine, result.success, value)
	return result
end

local function forget(entry: Entry)
	entry.generation += 1
	table.clear(entry.values)
	table.clear(entry.flights)
end

-- Forgets cached values for one clan, or every clan.
function Cache.clear(clanId: string?)
	if clanId then
		local entry = entries[string.lower(clanId)]
		if entry then
			forget(entry)
		end
		return
	end
	for _, entry in entries do
		forget(entry)
	end
end

return Cache
