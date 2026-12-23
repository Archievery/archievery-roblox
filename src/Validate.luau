--!strict

--[[
This is possibly the worst thing every written, but I don't trust people anymore
]]
local Platform = require("./Platform")

local Validate = {}

Validate.NULL = "__archievery_json_null_5b1e9c__"

local MAX_SAFE = 9007199254740991 -- 2^53 - 1

local function isFiniteNumber(value: any): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function isWhole(value: any): boolean
	return isFiniteNumber(value) and math.floor(value) == value and math.abs(value) <= MAX_SAFE
end

local function describe(value: any): string
	local kind = typeof(value)
	if kind == "string" then
		local text = value :: string
		if #text > 24 then
			text = string.sub(text, 1, 24) .. "…"
		end
		return `"{text}"`
	elseif kind == "number" or kind == "boolean" or kind == "nil" then
		return tostring(value)
	end
	return kind
end

local JS_SPACE: { [number]: boolean } = {
	[0x09] = true,
	[0x0A] = true,
	[0x0B] = true,
	[0x0C] = true,
	[0x0D] = true,
	[0x20] = true,
	[0xA0] = true,
	[0x1680] = true,
	[0x2028] = true,
	[0x2029] = true,
	[0x202F] = true,
	[0x205F] = true,
	[0x3000] = true,
	[0xFEFF] = true,
}
for codepoint = 0x2000, 0x200A do
	JS_SPACE[codepoint] = true
end

local function serverLength(text: string): number?
	if utf8.len(text) == nil then
		return nil
	end
	local codepoints = {}
	for _, codepoint in utf8.codes(text) do
		table.insert(codepoints, codepoint)
	end
	local first, last = 1, #codepoints
	while first <= last and JS_SPACE[codepoints[first]] do
		first += 1
	end
	while last >= first and JS_SPACE[codepoints[last]] do
		last -= 1
	end
	local units = 0
	for index = first, last do
		units += if codepoints[index] > 0xFFFF then 2 else 1
	end
	return units
end

local function daysFromCivil(year: number, month: number, day: number): number
	local y = if month <= 2 then year - 1 else year
	local era = (if y >= 0 then y else y - 399) // 400
	local yearOfEra = y - era * 400
	local dayOfYear = (153 * ((month + 9) % 12) + 2) // 5 + day - 1
	local dayOfEra = yearOfEra * 365 + yearOfEra // 4 - yearOfEra // 100 + dayOfYear
	return era * 146097 + dayOfEra - 719468
end

local DAYS_IN_MONTH = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

local function parseIso(text: string): number?
	-- YYYY-MM-DDTHH:MM
	local y, mo, d, h, mi, rest = string.match(text, "^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d)(.*)$")
	if y == nil then
		return nil
	end
	local s, fraction = "0", 0
	if rest ~= "Z" then
		local seconds, tail = string.match(rest :: string, "^:(%d%d)(.*)$")
		if seconds == nil then
			return nil
		end
		s = seconds :: string
		if tail ~= "Z" then
			local digits = string.match(tail :: string, "^%.(%d+)Z$")
			if digits == nil then
				return nil
			end
			fraction = tonumber("0." .. digits) :: number
		end
	end
	local year, month, day = tonumber(y) :: number, tonumber(mo) :: number, tonumber(d) :: number
	local hour, minute, second = tonumber(h) :: number, tonumber(mi) :: number, tonumber(s) :: number
	if month < 1 or month > 12 or hour > 23 or minute > 59 or second > 59 or day < 1 then
		return nil
	end
	local leap = (year % 4 == 0 and year % 100 ~= 0) or year % 400 == 0
	local monthDays = if month == 2 and leap then 29 else DAYS_IN_MONTH[month]
	if day > monthDays then
		return nil
	end
	return daysFromCivil(year, month, day) * 86400 + hour * 3600 + minute * 60 + second + fraction
end

function Validate.robloxId(value: any, field: string?): (string?, string?)
	local name = field or "robloxId"
	local userId = Platform.get().userIdOf(value)
	if userId ~= nil then
		value = userId
	end
	if type(value) == "number" then
		if not isWhole(value) or value < 1 then
			return nil, `{name} must be a Player or a positive whole UserId, got {describe(value)}`
		end
		return string.format("%d", value), nil
	elseif type(value) == "string" then
		if string.match(value, "^%d+$") and #value <= 20 then
			return value, nil
		end
		return nil, `{name} must be a Player, a UserId or a string of digits, got {describe(value)}`
	end
	return nil, `{name} must be a Player or a UserId, got {describe(value)}`
end

function Validate.xp(value: any, field: string, nonNegative: boolean): (string?, string?)
	local text: string
	if type(value) == "number" then
		if not isWhole(value) then
			return nil,
				`{field} must be a whole number no larger than 2^53 - 1 (send bigger values as strings), got {describe(
					value
				)}`
		end
		text = string.format("%d", value)
	elseif type(value) == "string" then
		if not string.match(value, "^%-?%d+$") then
			return nil, `{field} must be a whole number, got {describe(value)}`
		end
		local digits = string.gsub(value, "^%-", "")
		if #digits > 18 then
			return nil, `{field} has more than 18 digits`
		end
		text = value
	else
		return nil, `{field} must be a number or a string of digits, got {describe(value)}`
	end
	local negative = string.sub(text, 1, 1) == "-"
	local digits = string.gsub(text, "^%-?0*", "")
	if digits == "" then
		return "0", nil
	end
	if negative and nonNegative then
		return nil, `{field} cannot be negative`
	end
	return (if negative then "-" else "") .. digits, nil
end

function Validate.negate(xp: string): string
	if xp == "0" then
		return "0"
	end
	return "-" .. xp
end

function Validate.medal(value: any): (string?, string?)
	if type(value) == "number" then
		if not isWhole(value) or value < 1 then
			return nil, `medal must be a medal id or a positive medal number, got {describe(value)}`
		end
		return string.format("%d", value), nil
	elseif type(value) == "string" then
		local number = string.match(value, "^#(%d+)$")
		if number then
			local stripped = string.gsub(number, "^0+", "")
			if stripped == "" then
				return nil, "medal number must be 1 or more"
			end
			return stripped, nil
		end
		if value == "" or #value > 64 or string.find(value, "[%s/?#]") then
			return nil, `medal must be a medal id, a number or "#N", got {describe(value)}`
		end
		return value, nil
	end
	return nil, `medal must be a medal id, a number or "#N", got {describe(value)}`
end

function Validate.rank(value: any): (string?, string?)
	if type(value) == "table" and type(value.id) == "string" then
		value = value.id
	end
	if type(value) == "number" then
		return nil, "setRank takes a rank id or a Rank from getRanks(), not a number"
	end
	if type(value) ~= "string" or value == "" or #value > 64 or string.find(value, "[%s/?#]") then
		return nil, `rank must be a rank id or a Rank from getRanks(), got {describe(value)}`
	end
	return value, nil
end

function Validate.entryId(value: any): (string?, string?)
	if type(value) ~= "string" or value == "" or #value > 64 or string.find(value, "[%s/?#]") then
		return nil, `entryId must be a blacklist entry id, got {describe(value)}`
	end
	return value, nil
end

function Validate.count(value: any): (number?, string?)
	if value == nil then
		return nil, nil
	end
	if not isWhole(value) or value < 1 or value > 10 then
		return nil, `count must be a whole number from 1 to 10, got {describe(value)}`
	end
	return value, nil
end

function Validate.text(value: any, field: string, maxChars: number): (string?, string?)
	if value == nil then
		return nil, nil
	end
	if value == false then
		return Validate.NULL, nil
	end
	if type(value) ~= "string" then
		return nil, `{field} must be a string (or false to clear it), got {describe(value)}`
	end
	if string.find(value, Validate.NULL, 1, true) then
		return nil, `{field} contains a reserved sequence`
	end
	local length = serverLength(value)
	if length == nil then
		return nil, `{field} must be valid UTF-8`
	end
	if length > maxChars then
		return nil, `{field} cannot exceed {maxChars} characters (emoji and some symbols count as 2)`
	end
	return value, nil
end

function Validate.expiresAt(value: any): (string?, string?)
	if value == nil then
		return nil, nil
	end
	if value == false then
		return Validate.NULL, nil
	end
	local platform = Platform.get()
	local iso: string
	local fromDateTime = platform.dateTimeToIso(value)
	if fromDateTime then
		iso = fromDateTime
	elseif type(value) == "number" then
		if not isFiniteNumber(value) then
			return nil, `expiresAt must be a DateTime, unix seconds or an ISO 8601 string, got {describe(value)}`
		end
		if value <= platform.now() then
			return nil, "expiresAt must be in the future"
		end
		return platform.isoDate(value), nil
	elseif type(value) == "string" then
		iso = value
	else
		return nil, `expiresAt must be a DateTime, unix seconds, an ISO 8601 string or false, got {describe(value)}`
	end
	local at = parseIso(iso)
	if at == nil then
		return nil, `expiresAt must be an ISO 8601 UTC time like "2027-01-31T12:00:00Z", got {describe(iso)}`
	end
	if at <= platform.now() then
		return nil, "expiresAt must be in the future"
	end
	return iso, nil
end

local CALL_FIELDS = { idempotencyKey = true, timeout = true, deadline = true, retries = true }

function Validate.fields(value: any, name: string, allowed: { [string]: boolean }, withCallOptions: boolean): string?
	if value == nil then
		return nil
	end
	if type(value) ~= "table" then
		return `{name} must be a table, got {typeof(value)}`
	end
	for field in value do
		if type(field) ~= "string" or not (allowed[field] or (withCallOptions and CALL_FIELDS[field])) then
			return `unknown field {tostring(field)} in {name}`
		end
	end
	return nil
end

export type QueryPair = { string }

local function page(query: { [string]: any }, out: { QueryPair }): string?
	if query.skip ~= nil then
		if not isWhole(query.skip) or query.skip < 0 then
			return `skip must be a whole number of 0 or more, got {describe(query.skip)}`
		end
		table.insert(out, { "skip", string.format("%d", query.skip) })
	end
	if query.take ~= nil then
		if not isWhole(query.take) or query.take < 1 or query.take > 100 then
			return `take must be a whole number from 1 to 100, got {describe(query.take)}`
		end
		table.insert(out, { "take", string.format("%d", query.take) })
	end
	return nil
end

local function search(query: { [string]: any }, out: { QueryPair }): string?
	if query.search ~= nil then
		if type(query.search) ~= "string" then
			return `search must be a string, got {describe(query.search)}`
		end
		local length = serverLength(query.search)
		if length == nil or length > 50 then
			return "search cannot exceed 50 characters"
		end
		table.insert(out, { "search", query.search })
	end
	return nil
end

local function enum(query: { [string]: any }, field: string, values: { string }, out: { QueryPair }): string?
	local value = query[field]
	if value == nil then
		return nil
	end
	if table.find(values, value) == nil then
		return `{field} must be one of {table.concat(values, ", ")}, got {describe(value)}`
	end
	table.insert(out, { field, value })
	return nil
end

function Validate.membersQuery(query: any): ({ QueryPair }?, string?)
	local out = {}
	if query == nil then
		return out, nil
	end
	local bad = Validate.fields(
		query,
		"query",
		{ skip = true, take = true, sortBy = true, sortDir = true, rankId = true, search = true },
		false
	)
	if bad then
		return nil, bad
	end
	local err = page(query, out)
		or enum(query, "sortBy", { "xp", "rank", "medalCount" }, out)
		or enum(query, "sortDir", { "asc", "desc" }, out)
		or search(query, out)
	if err then
		return nil, err
	end
	if query.rankId ~= nil then
		local rankId, rankErr = Validate.rank(query.rankId)
		if not rankId then
			return nil, rankErr
		end
		table.insert(out, { "rankId", rankId })
	end
	return out, nil
end

function Validate.pageQuery(query: any): ({ QueryPair }?, string?)
	local out = {}
	if query == nil then
		return out, nil
	end
	local bad = Validate.fields(query, "options", { skip = true, take = true }, false)
	if bad then
		return nil, bad
	end
	local err = page(query, out)
	if err then
		return nil, err
	end
	return out, nil
end

function Validate.joinRequestsQuery(query: any): ({ QueryPair }?, string?)
	local out = {}
	if query == nil then
		return out, nil
	end
	local bad =
		Validate.fields(query, "query", { verdict = true, search = true, sort = true, skip = true, take = true }, false)
	if bad then
		return nil, bad
	end
	local err = enum(query, "verdict", { "READY", "WAITING", "BLOCKED" }, out)
		or search(query, out)
		or enum(query, "sort", { "oldest", "newest" }, out)
		or page(query, out)
	if err then
		return nil, err
	end
	return out, nil
end

export type XpChange = { robloxId: string, amount: string }

function Validate.batch(changes: any, maxEntries: number): ({ XpChange }?, string?)
	if type(changes) ~= "table" then
		return nil, `changes must be a list of {"{ robloxId, amount }"} or a {"{ [userId] = amount }"} map`
	end
	local out: { XpChange } = {}
	local seen: { [string]: boolean } = {}
	local count = 0
	for _ in changes do
		count += 1
	end
	if count == 0 then
		return nil, "changes is empty"
	end
	if count > maxEntries then
		return nil, `changes holds {count} entries; the most one call takes is {maxEntries}`
	end

	local isList = #changes == count and type(changes[1]) == "table"
	local function add(rawId: any, rawAmount: any, where: string): string?
		local id, idErr = Validate.robloxId(rawId, where .. ".robloxId")
		if not id then
			return idErr
		end
		local amount, amountErr = Validate.xp(rawAmount, where .. ".amount", false)
		if not amount then
			return amountErr
		end
		if seen[id] then
			return `member {id} appears more than once in changes`
		end
		seen[id] = true
		table.insert(out, { robloxId = id, amount = amount })
		return nil
	end

	if isList then
		for index, entry in ipairs(changes) do
			if type(entry) ~= "table" then
				return nil, `changes[{index}] must be a table {"{ robloxId, amount }"}`
			end
			local bad = Validate.fields(entry, `changes[{index}]`, { robloxId = true, amount = true }, false)
			if bad then
				return nil, bad
			end
			local err = add((entry :: any).robloxId, (entry :: any).amount, `changes[{index}]`)
			if err then
				return nil, err
			end
		end
	else
		local keys = {}
		for key in changes do
			table.insert(keys, key)
		end
		table.sort(keys, function(a, b)
			return tostring(a) < tostring(b)
		end)
		for _, key in keys do
			local err = add(key, changes[key], `changes[{tostring(key)}]`)
			if err then
				return nil, err
			end
		end
	end
	return out, nil
end

return Validate
--[[
if you read through this, you've also lost hope for humanity
]]
