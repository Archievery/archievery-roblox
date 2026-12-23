--!strict

local Cache = require("./Cache")
local Credential = require("./Credential")
local Flight = require("./Flight")
local Idempotency = require("./Idempotency")
local Log = require("./Log")
local Platform = require("./Platform")
local RateLimiter = require("./RateLimiter")
local Request = require("./Request")
local Result = require("./Result")
local Settings = require("./Settings")
local Shutdown = require("./Shutdown")
local Types = require("./Types")
local Validate = require("./Validate")

type ApiError = Types.ApiError
type Resolved = Types.Resolved
type Result<T> = Types.Result<T>

local Client = {}
Client.__index = Client

local BATCH_CHUNK = 100
local MAX_BATCH = BATCH_CHUNK * Idempotency.MAX_CHUNKS

local nextScope = 0

local function check(self: any, method: string)
	if type(self) ~= "table" or getmetatable(self) ~= Client then
		error(`Archievery: call this as client:{method}(...) with a colon, not client.{method}(...)`, 3)
	end
end

local function removedResult(self: any, key: string?): Result<any>
	return Result.fail(Result.localError("KEY_REMOVED", `the key "{self.name}" was removed`), { idempotencyKey = key })
end

local function settingsFor(self: any, call: Settings.Partial?): Resolved
	return Settings.resolve(self._overrides, call)
end

local function decodeError(res: Result<any>, detail: string): Result<any>
	return Result.fail(
		Result.error({
			code = "DECODE_ERROR",
			message = `HTTP {res.status}, but the body was not the expected shape ({detail})`,
			status = res.status,
		}),
		{ status = res.status, attempts = res.attempts, replayed = res.replayed, idempotencyKey = res.idempotencyKey }
	)
end

local function shape(res: Result<any>, unwrap: (body: any) -> any): Result<any>
	if not res.success then
		return res
	end
	local ok, data = pcall(unwrap, res.data)
	if not ok then
		return decodeError(res, tostring(data))
	end
	res.data = data
	return res
end

local function need(value: any, what: string): any
	if value == nil then
		error(`missing {what}`, 0)
	end
	return value
end

local function encode(segment: string): string
	return Platform.get().urlEncode(segment)
end

type Call = { key: string?, settings: Resolved, deadlineAt: number }

local function readCall(self: any): Call
	local settings = settingsFor(self)
	return { key = nil, settings = settings, deadlineAt = Platform.get().clock() + settings.deadline.read }
end

local function deadlineFailure(what: string, key: string?): Result<any>
	return Result.fail(Result.localError("DEADLINE_EXCEEDED", `ran out of time waiting for {what}`), {
		idempotencyKey = key,
	})
end

local function fetchKeyInfo(self: any, call: Call): Result<any>
	local res = Request.send(
		self._handle,
		{ method = "GET", path = "/key", kind = "read", cost = 0, deadlineAt = call.deadlineAt },
		call.settings,
		nil
	)
	return shape(res, function(body)
		local key = need(body.key, "key")
		need(key.clanId, "key.clanId")
		return key
	end)
end

local function storeKeyInfo(self: any, res: Result<any>, generation: number)
	if not res.success or self._removed then
		return
	end
	if self._keyInfoGeneration == generation then
		self._keyInfo = Cache.deepCopy(res.data)
	end
	if self._clanId == nil then
		self._clanId = res.data.clanId
	end
end

local function loadKeyInfo(self: any, call: Call): Result<any>
	local flight = self._keyInfoFlight
	if flight and Flight.isStale(flight) then
		self._keyInfoFlight = nil
		flight = nil
	end
	if flight then
		local outcome = Flight.wait(flight, call.deadlineAt)
		if outcome == "done" and flight.ok then
			return Result.ok(Cache.deepCopy(flight.value), { status = 200, attempts = 0 })
		elseif outcome == "timeout" then
			return deadlineFailure("another call's GET /key", nil)
		elseif outcome == "stale" then
			if self._keyInfoFlight == flight then
				self._keyInfoFlight = nil
			end
			return loadKeyInfo(self, call)
		end
		local generation = self._keyInfoGeneration
		local res = fetchKeyInfo(self, call)
		storeKeyInfo(self, res, generation)
		return res
	end
	local mine = Flight.start(call.deadlineAt + Request.LEASE_GRACE)
	self._keyInfoFlight = mine
	local generation = self._keyInfoGeneration
	local ok, res = pcall(fetchKeyInfo, self, call)
	if not ok then
		res = Result.fail(Result.localError("HTTP_ERROR", `unexpected error: {tostring(res)}`))
	end
	if self._keyInfoFlight == mine then
		self._keyInfoFlight = nil
	end
	storeKeyInfo(self, res, generation)
	Flight.finish(mine, res.success, if res.success then Cache.deepCopy(res.data) else nil)
	return res
end

local function resolveClan(self: any, call: Call): (string?, Result<any>?)
	if self._clanId then
		return self._clanId, nil
	end
	local res = loadKeyInfo(self, call)
	if res.success and self._clanId then
		return self._clanId, nil
	end
	if self._removed then
		return nil, removedResult(self, call.key)
	end
	if res.success then
		return nil, decodeError(res, "no clan id")
	end
	return nil,
		Result.fail(res.error :: ApiError, {
			status = res.status,
			attempts = res.attempts,
			replayed = res.replayed,
			idempotencyKey = call.key,
		})
end

local function clanPath(clanId: string): string
	return "/clans/" .. encode(clanId)
end

local function read(self: any, subpath: string, query: { { string } }?, unwrap: (any) -> any, call: Call?): Result<any>
	if self._removed then
		return removedResult(self, nil)
	end
	local c = call or readCall(self)
	local clanId, failure = resolveClan(self, c)
	if failure then
		return failure
	end
	local id = clanId :: string
	local res = Request.send(self._handle, {
		method = "GET",
		path = clanPath(id) .. subpath,
		query = query,
		kind = "read",
		cost = 0,
		clanId = id,
		deadlineAt = c.deadlineAt,
	}, c.settings, nil)
	return shape(res, unwrap)
end

type WriteCtx = Call

local function begin(self: any, method: string, options: any, allowed: { [string]: boolean }): (WriteCtx?, Result<any>?)
	if options ~= nil and type(options) ~= "table" then
		return nil, Result.invalid(`{method} options must be a table, got {typeof(options)}`)
	end
	local opts = options or {}
	local base = settingsFor(self)
	local key: string? = nil
	local supplied = opts.idempotencyKey
	if supplied == nil then
		if base.idempotency then
			key = Idempotency.generate()
		end
	elseif supplied == false then
		key = nil
	else
		local bad = Idempotency.validate(supplied)
		if bad then
			return nil, Result.invalid(bad)
		end
		key = supplied
	end

	local badField = Validate.fields(opts, method .. " options", allowed, true)
	if badField then
		return nil, Result.invalid(badField, key)
	end
	local call, callError = Settings.callOverrides(opts)
	if call == nil then
		return nil, Result.invalid(callError or "bad options", key)
	end
	if self._removed then
		return nil, removedResult(self, key)
	end
	local settings = settingsFor(self, call)
	return { key = key, settings = settings, deadlineAt = Platform.get().clock() + settings.deadline.write }, nil
end

local function shapeWrite(res: Result<any>, unwrap: (any) -> any): Result<any>
	local shaped = shape(res, unwrap)
	if res.success and not shaped.success then
		local err = Request.withAmbiguity(shaped.error :: ApiError, res.idempotencyKey ~= nil)
		return Result.fail(err, {
			status = shaped.status,
			attempts = shaped.attempts,
			replayed = shaped.replayed,
			idempotencyKey = shaped.idempotencyKey,
		})
	end
	return shaped
end

local function write(
	self: any,
	ctx: WriteCtx,
	method: string,
	subpath: string,
	body: { [string]: any }?,
	query: { { string } }?,
	cost: number,
	unwrap: (any) -> any
): Result<any>
	local clanId, failure = resolveClan(self, ctx)
	if failure then
		return failure
	end
	local id = clanId :: string
	local res = Request.send(self._handle, {
		method = method,
		path = clanPath(id) .. subpath,
		query = query,
		body = body,
		kind = "write",
		cost = cost,
		clanId = id,
		deadlineAt = ctx.deadlineAt,
	}, ctx.settings, ctx.key)
	return shapeWrite(res, unwrap)
end

local function invalid(message: string?, ctx: WriteCtx?): Result<any>
	return Result.invalid(message or "invalid argument", if ctx then ctx.key else nil)
end

local function verboseOn(self: any): boolean
	return settingsFor(self).verbose
end

export type Registry = { removeClient: (client: any) -> boolean }

function Client.new(
	name: string,
	credential: Credential.Credential,
	overrides: Settings.Partial,
	clanId: string?,
	source: { kind: string, value: any },
	budget: string,
	registry: Registry
): any
	nextScope += 1
	local self = setmetatable({
		name = name,
		_credential = credential,
		_overrides = overrides,
		_clanId = clanId,
		_givenClanId = clanId,
		_source = source,
		_scope = `{name}#{nextScope}`,
		_budget = budget,
		_removed = false,
		_keyInfo = nil,
		_keyInfoFlight = nil,
		_keyInfoGeneration = 0,
		_registry = registry,
		_handle = nil,
	}, Client) :: any
	self._handle = {
		name = name,
		scope = self._scope,
		budget = budget,
		isRemoved = function()
			return self._removed
		end,
		authorization = function()
			return Credential.authorization(self._credential, name)
		end,
	}
	return self
end

function Client._destroy(self: any)
	if self._removed then
		return
	end
	self._removed = true
	Credential.clear(self._credential)
	self._keyInfo = nil
	RateLimiter.removeScope(self._scope)
	Shutdown.wakeScope(self._scope)
end

function Client.remove(self: any): boolean
	check(self, "remove")
	if self._removed then
		return false
	end
	return self._registry.removeClient(self)
end

function Client.clearKeyInfo(self: any)
	check(self, "clearKeyInfo")
	self._keyInfo = nil
	self._keyInfoGeneration += 1
	self._keyInfoFlight = nil
end

function Client.clearCache(self: any)
	check(self, "clearCache")
	Client.clearKeyInfo(self)
	if self._clanId then
		Cache.clear(self._clanId)
	end
end

function Client.getKeyInfo(self: any, options: any?): Result<any>
	check(self, "getKeyInfo")
	local bad = Validate.fields(options, "getKeyInfo options", { refresh = true }, false)
	if bad then
		return Result.invalid(bad)
	end
	if self._removed then
		return removedResult(self, nil)
	end
	local call = readCall(self)
	local refresh = options ~= nil and options.refresh == true
	if call.settings.cache and not refresh and self._keyInfo then
		Log.verbose(call.settings.verbose, self.name, "GET /key (cached)")
		return Result.ok(Cache.deepCopy(self._keyInfo), { status = 200, attempts = 0 })
	end
	return loadKeyInfo(self, call)
end

function Client.getClan(self: any): Result<any>
	check(self, "getClan")
	return read(self, "", nil, function(body)
		return need(body.clan, "clan")
	end)
end

local function cachedList(self: any, method: string, kind: string, field: string, options: any?): Result<any>
	check(self, method)
	local bad = Validate.fields(options, method .. " options", { refresh = true }, false)
	if bad then
		return Result.invalid(bad)
	end
	if self._removed then
		return removedResult(self, nil)
	end
	local call = readCall(self)
	local clanId, failure = resolveClan(self, call)
	if failure then
		return failure
	end
	local settings = call.settings
	return Cache.get(clanId :: string, kind, {
		enabled = settings.cache,
		refresh = options ~= nil and options.refresh == true,
		onHit = function()
			Log.verbose(settings.verbose, self.name, `GET /{kind} (cached)`)
		end,
		giveUpAt = call.deadlineAt,
		leaseUntil = call.deadlineAt + Request.LEASE_GRACE,
	}, function()
		return read(self, "/" .. kind, nil, function(body)
			return need(body[field], field)
		end, call)
	end)
end

function Client.getRanks(self: any, options: any?): Result<any>
	return cachedList(self, "getRanks", "ranks", "ranks", options)
end

function Client.getMedals(self: any, options: any?): Result<any>
	return cachedList(self, "getMedals", "medals", "medals", options)
end

local function page(field: string)
	return function(body: any)
		return {
			[field] = need(body[field], field),
			total = body.total,
			skip = body.skip,
			take = body.take,
		}
	end
end

function Client.getMembers(self: any, query: any?): Result<any>
	check(self, "getMembers")
	local pairs, err = Validate.membersQuery(query)
	if pairs == nil then
		return Result.invalid(err or "bad query")
	end
	return read(self, "/members", pairs, page("members"))
end

function Client.getMember(self: any, member: any): Result<any>
	check(self, "getMember")
	local id, err = Validate.robloxId(member)
	if id == nil then
		return Result.invalid(err or "bad member")
	end
	return read(self, "/members/" .. encode(id), nil, function(body)
		return need(body.member, "member")
	end)
end

function Client.getMemberMedals(self: any, member: any): Result<any>
	check(self, "getMemberMedals")
	local id, err = Validate.robloxId(member)
	if id == nil then
		return Result.invalid(err or "bad member")
	end
	return read(self, "/members/" .. encode(id) .. "/medals", nil, function(body)
		return {
			medals = need(body.medals, "medals"),
			totalAwards = body.totalAwards,
			blacklisted = body.blacklisted == true,
		}
	end)
end

function Client.getMedalHolders(self: any, medal: any, options: any?): Result<any>
	check(self, "getMedalHolders")
	local medalId, err = Validate.medal(medal)
	if medalId == nil then
		return Result.invalid(err or "bad medal")
	end
	local pairs, queryErr = Validate.pageQuery(options)
	if pairs == nil then
		return Result.invalid(queryErr or "bad options")
	end
	return read(self, "/medals/" .. encode(medalId) .. "/holders", pairs, page("holders"))
end

function Client.getJoinRequests(self: any, query: any?): Result<any>
	check(self, "getJoinRequests")
	local pairs, err = Validate.joinRequestsQuery(query)
	if pairs == nil then
		return Result.invalid(err or "bad query")
	end
	return read(self, "/join-requests", pairs, page("requests"))
end

function Client.getBlacklist(self: any): Result<any>
	check(self, "getBlacklist")
	return read(self, "/blacklist", nil, function(body)
		return need(body.entries, "entries")
	end)
end

local function xpResult(body: any): any
	return {
		robloxId = need(body.robloxId, "robloxId"),
		xp = body.xp,
		rankChangedTo = body.rankChangedTo,
	}
end

local NO_FIELDS = {}

local function xpWrite(
	self: any,
	method: string,
	member: any,
	amount: any,
	options: any?,
	mode: "add" | "remove" | "set"
): Result<any>
	check(self, method)
	local ctx, failure = begin(self, method, options, NO_FIELDS)
	if ctx == nil then
		return failure :: Result<any>
	end
	local id, idErr = Validate.robloxId(member)
	if id == nil then
		return invalid(idErr, ctx)
	end
	local field = if mode == "set" then "value" else "amount"
	local xp, xpErr = Validate.xp(amount, field, mode ~= "add")
	if xp == nil then
		return invalid(xpErr, ctx)
	end
	local path = "/members/" .. encode(id) .. "/xp"
	if mode == "set" then
		return write(self, ctx, "PUT", path, { value = xp }, nil, 1, xpResult)
	end
	local sent = if mode == "remove" then Validate.negate(xp) else xp
	return write(self, ctx, "POST", path, { amount = sent }, nil, 1, xpResult)
end

function Client.addXp(self: any, member: any, amount: any, options: any?): Result<any>
	return xpWrite(self, "addXp", member, amount, options, "add")
end

function Client.removeXp(self: any, member: any, amount: any, options: any?): Result<any>
	return xpWrite(self, "removeXp", member, amount, options, "remove")
end

function Client.setXp(self: any, member: any, value: any, options: any?): Result<any>
	return xpWrite(self, "setXp", member, value, options, "set")
end

local function stopsBatch(err: ApiError): boolean
	if err.status == 401 or err.status == 403 then
		return true
	end
	local code = err.code
	return code == "KEY_REMOVED"
		or code == "SECRET_NOT_FOUND"
		or code == "HTTP_DISABLED"
		or code == "LOCAL_RATE_LIMITED"
		or code == "IDEMPOTENCY_KEY_EXHAUSTED"
end

function Client.batchXp(self: any, changes: any, options: any?): Result<any>
	check(self, "batchXp")
	local ctx, failure = begin(self, "batchXp", options, NO_FIELDS)
	if ctx == nil then
		return failure :: Result<any>
	end
	local list, err = Validate.batch(changes, MAX_BATCH)
	if list == nil then
		return invalid(err, ctx)
	end
	local clanId, clanFailure = resolveClan(self, ctx)
	if clanFailure then
		return clanFailure
	end
	local id = clanId :: string
	local platform = Platform.get()

	local chunks = {}
	for start = 1, #list, BATCH_CHUNK do
		table.insert(chunks, table.move(list, start, math.min(start + BATCH_CHUNK - 1, #list), 1, {}))
	end

	local results = {}
	local chunkErrors: { ApiError } = {}
	local attempts = 0
	local lastStatus = 0
	local anySuccess = false
	local allReplayed = true
	local stopped: ApiError? = nil
	local notApplied = 0

	for index, chunk in chunks do
		if stopped then
			for _, change in chunk do
				table.insert(results, {
					robloxId = change.robloxId,
					applied = false,
					code = stopped.code,
					message = `not sent: an earlier chunk failed with {stopped.code}`,
				})
			end
			notApplied += #chunk
			continue
		end
		local chunkKey = ctx.key
		if chunkKey and #chunks > 1 then
			chunkKey = Idempotency.chunk(chunkKey, index)
		end
		local chunkDeadline = if index == 1
			then ctx.deadlineAt
			else math.max(ctx.deadlineAt, platform.clock() + ctx.settings.deadline.write)
		local res = Request.send(self._handle, {
			method = "POST",
			path = clanPath(id) .. "/xp",
			body = { changes = chunk },
			kind = "write",
			cost = #chunk,
			clanId = id,
			deadlineAt = chunkDeadline,
			reportKey = ctx.key,
		}, ctx.settings, chunkKey)
		attempts += res.attempts
		lastStatus = res.status
		local entries = if res.success and type(res.data) == "table" then res.data.results else nil
		if res.success and type(entries) == "table" then
			anySuccess = true
			allReplayed = allReplayed and res.replayed
			for _, entry in entries do
				if entry.applied ~= true then
					notApplied += 1
				end
				table.insert(results, entry)
			end
		else
			allReplayed = false
			local chunkError = res.error
			if chunkError == nil then
				chunkError = Request.withAmbiguity(
					Result.error({ code = "DECODE_ERROR", message = "batch answer had no results", status = res.status }),
					chunkKey ~= nil
				)
			end
			local failed = chunkError :: ApiError
			table.insert(chunkErrors, failed)
			for _, change in chunk do
				table.insert(results, {
					robloxId = change.robloxId,
					applied = false,
					ambiguous = if failed.ambiguous then true else nil,
					code = failed.code,
					message = failed.message,
				})
			end
			notApplied += #chunk
			if stopsBatch(failed) then
				stopped = failed
			end
		end
	end

	if notApplied > 0 then
		Log.verbose(
			verboseOn(self),
			self.name,
			`batchXp: success, but {notApplied} of {#list} changes were not applied`
		)
	end
	if not anySuccess then
		local reported = chunkErrors[1]
		local rank = 0
		for _, chunkError in chunkErrors do
			local score = if not chunkError.ambiguous then 0 elseif chunkError.safeToResend then 1 else 2
			if score > rank then
				reported, rank = chunkError, score
			end
		end
		return Result.fail(reported, {
			status = lastStatus,
			attempts = attempts,
			replayed = false,
			idempotencyKey = ctx.key,
		})
	end
	return Result.ok({ results = results, chunkErrors = chunkErrors }, {
		status = lastStatus,
		attempts = attempts,
		replayed = allReplayed,
		idempotencyKey = ctx.key,
	})
end

local function rankResult(body: any): any
	return { robloxId = need(body.robloxId, "robloxId"), rank = body.rank }
end

local function memberWrite(
	self: any,
	method: string,
	member: any,
	options: any?,
	verb: string,
	path: string,
	unwrap: (any) -> any
): Result<any>
	check(self, method)
	local ctx, failure = begin(self, method, options, NO_FIELDS)
	if ctx == nil then
		return failure :: Result<any>
	end
	local id, err = Validate.robloxId(member)
	if id == nil then
		return invalid(err, ctx)
	end
	return write(self, ctx, verb, string.format(path, encode(id)), nil, nil, 1, unwrap)
end

function Client.promote(self: any, member: any, options: any?): Result<any>
	return memberWrite(self, "promote", member, options, "POST", "/members/%s/promote", rankResult)
end

function Client.demote(self: any, member: any, options: any?): Result<any>
	return memberWrite(self, "demote", member, options, "POST", "/members/%s/demote", rankResult)
end

function Client.setRank(self: any, member: any, rank: any, options: any?): Result<any>
	check(self, "setRank")
	local ctx, failure = begin(self, "setRank", options, NO_FIELDS)
	if ctx == nil then
		return failure :: Result<any>
	end
	local id, err = Validate.robloxId(member)
	if id == nil then
		return invalid(err, ctx)
	end
	local rankId, rankErr = Validate.rank(rank)
	if rankId == nil then
		return invalid(rankErr, ctx)
	end
	return write(self, ctx, "PUT", "/members/" .. encode(id) .. "/rank", { rankId = rankId }, nil, 1, rankResult)
end

function Client.removeMember(self: any, member: any, options: any?): Result<any>
	return memberWrite(self, "removeMember", member, options, "DELETE", "/members/%s", function(body)
		return { robloxId = need(body.robloxId, "robloxId") }
	end)
end

local function decide(self: any, method: string, member: any, options: any?, action: string): Result<any>
	local res = memberWrite(self, method, member, options, "POST", "/join-requests/%s/" .. action, function(body)
		return {
			robloxId = need(body.robloxId, "robloxId"),
			outcome = need(body.outcome, "outcome"),
			decided = body.decided == true,
			message = body.message,
		}
	end)
	if res.success and res.data and not res.data.decided then
		Log.verbose(verboseOn(self), self.name, `{method}: success, but not decided ({res.data.outcome})`)
	end
	return res
end

function Client.acceptJoinRequest(self: any, member: any, options: any?): Result<any>
	return decide(self, "acceptJoinRequest", member, options, "accept")
end

function Client.declineJoinRequest(self: any, member: any, options: any?): Result<any>
	return decide(self, "declineJoinRequest", member, options, "decline")
end

function Client.awardMedal(self: any, member: any, medal: any, options: any?): Result<any>
	check(self, "awardMedal")
	local ctx, failure = begin(self, "awardMedal", options, { count = true, note = true })
	if ctx == nil then
		return failure :: Result<any>
	end
	local opts = options or {}
	local id, err = Validate.robloxId(member)
	if id == nil then
		return invalid(err, ctx)
	end
	local medalId, medalErr = Validate.medal(medal)
	if medalId == nil then
		return invalid(medalErr, ctx)
	end
	local body: { [string]: any } = {}
	local hasBody = false
	if opts.count ~= nil then
		local count, countErr = Validate.count(opts.count)
		if count == nil then
			return invalid(countErr, ctx)
		end
		body.count = count
		hasBody = true
	end
	if opts.note ~= nil then
		local note, noteErr = Validate.text(opts.note, "note", 255)
		if note == nil then
			return invalid(noteErr, ctx)
		end
		body.note = note
		hasBody = true
	end
	local path = "/members/" .. encode(id) .. "/medals/" .. encode(medalId)
	return write(self, ctx, "POST", path, if hasBody then body else nil, nil, 1, function(answer)
		return {
			robloxId = need(answer.robloxId, "robloxId"),
			medalId = need(answer.medalId, "medalId"),
			awarded = answer.awarded,
			total = answer.total,
		}
	end)
end

function Client.unawardMedal(self: any, member: any, medal: any, options: any?): Result<any>
	check(self, "unawardMedal")
	local ctx, failure = begin(self, "unawardMedal", options, { all = true })
	if ctx == nil then
		return failure :: Result<any>
	end
	local opts = options or {}
	local id, err = Validate.robloxId(member)
	if id == nil then
		return invalid(err, ctx)
	end
	local medalId, medalErr = Validate.medal(medal)
	if medalId == nil then
		return invalid(medalErr, ctx)
	end
	if opts.all ~= nil and type(opts.all) ~= "boolean" then
		return invalid("all must be true or false", ctx)
	end
	local query = if opts.all then { { "all", "true" } } else nil
	local path = "/members/" .. encode(id) .. "/medals/" .. encode(medalId)
	return write(self, ctx, "DELETE", path, nil, query, 1, function(answer)
		return {
			robloxId = need(answer.robloxId, "robloxId"),
			medalId = need(answer.medalId, "medalId"),
			removed = answer.removed,
			remaining = answer.remaining,
		}
	end)
end

local function entryResult(body: any): any
	return need(body.entry, "entry")
end

function Client.addToBlacklist(self: any, options: any): Result<any>
	check(self, "addToBlacklist")
	if type(options) ~= "table" then
		return Result.invalid("addToBlacklist takes a table { robloxId, reason?, expiresAt? }")
	end
	local ctx, failure = begin(self, "addToBlacklist", options, { robloxId = true, reason = true, expiresAt = true })
	if ctx == nil then
		return failure :: Result<any>
	end
	local id, err = Validate.robloxId(options.robloxId)
	if id == nil then
		return invalid(err, ctx)
	end
	local body: { [string]: any } = { robloxId = id }
	if options.reason ~= nil then
		local reason, reasonErr = Validate.text(options.reason, "reason", 500)
		if reason == nil then
			return invalid(reasonErr, ctx)
		end
		body.reason = reason
	end
	if options.expiresAt ~= nil then
		local expiresAt, expiresErr = Validate.expiresAt(options.expiresAt)
		if expiresAt == nil then
			return invalid(expiresErr, ctx)
		end
		body.expiresAt = expiresAt
	end
	return write(self, ctx, "POST", "/blacklist", body, nil, 1, entryResult)
end

function Client.updateBlacklistEntry(self: any, entryId: any, options: any): Result<any>
	check(self, "updateBlacklistEntry")
	local ctx, failure = begin(self, "updateBlacklistEntry", options, { reason = true, expiresAt = true })
	if ctx == nil then
		return failure :: Result<any>
	end
	local id, err = Validate.entryId(entryId)
	if id == nil then
		return invalid(err, ctx)
	end
	local opts = options or {}
	local body: { [string]: any } = {}
	local hasField = false
	if opts.reason ~= nil then
		local reason, reasonErr = Validate.text(opts.reason, "reason", 500)
		if reason == nil then
			return invalid(reasonErr, ctx)
		end
		body.reason = reason
		hasField = true
	end
	if opts.expiresAt ~= nil then
		local expiresAt, expiresErr = Validate.expiresAt(opts.expiresAt)
		if expiresAt == nil then
			return invalid(expiresErr, ctx)
		end
		body.expiresAt = expiresAt
		hasField = true
	end
	if not hasField then
		return invalid("updateBlacklistEntry needs reason or expiresAt", ctx)
	end
	return write(self, ctx, "PATCH", "/blacklist/" .. encode(id), body, nil, 0, entryResult)
end

local function removedEntry(body: any): any
	return { entryId = need(body.entryId, "entryId") }
end

function Client.removeBlacklistEntry(self: any, entryId: any, options: any?): Result<any>
	check(self, "removeBlacklistEntry")
	local ctx, failure = begin(self, "removeBlacklistEntry", options, NO_FIELDS)
	if ctx == nil then
		return failure :: Result<any>
	end
	local id, err = Validate.entryId(entryId)
	if id == nil then
		return invalid(err, ctx)
	end
	return write(self, ctx, "DELETE", "/blacklist/" .. encode(id), nil, nil, 0, removedEntry)
end

local REMOVAL_MEMORY = 24 * 60 * 60
local removals: { [string]: string } = {}
local removalOrder: { { id: string, at: number } } = {}

local function rememberRemoval(id: string, entryId: string)
	local now = Platform.get().clock()
	while #removalOrder > 0 and removalOrder[1].at < now - REMOVAL_MEMORY do
		local old = table.remove(removalOrder, 1) :: { id: string, at: number }
		removals[old.id] = nil
	end
	if removals[id] == nil then
		table.insert(removalOrder, { id = id, at = now })
	end
	removals[id] = entryId
end

function Client.removeFromBlacklist(self: any, member: any, options: any?): Result<any>
	check(self, "removeFromBlacklist")
	local ctx, failure = begin(self, "removeFromBlacklist", options, NO_FIELDS)
	if ctx == nil then
		return failure :: Result<any>
	end
	local id, err = Validate.robloxId(member)
	if id == nil then
		return invalid(err, ctx)
	end
	local memory = if ctx.key then `{self._budget}|{ctx.key}|{id}` else nil
	local known = if memory then removals[memory] else nil
	if known then
		return write(self, ctx, "DELETE", "/blacklist/" .. encode(known), nil, nil, 0, removedEntry)
	end
	local list = read(self, "/blacklist", nil, function(body)
		return need(body.entries, "entries")
	end, { key = nil, settings = ctx.settings, deadlineAt = ctx.deadlineAt })
	if not list.success then
		return Result.fail(list.error :: ApiError, {
			status = list.status,
			attempts = list.attempts,
			replayed = list.replayed,
			idempotencyKey = ctx.key,
		})
	end
	for _, entry in list.data :: any do
		if type(entry) == "table" and entry.robloxId == id and type(entry.id) == "string" then
			if memory then
				rememberRemoval(memory, entry.id)
			end
			return write(self, ctx, "DELETE", "/blacklist/" .. encode(entry.id), nil, nil, 0, removedEntry)
		end
	end
	return Result.fail(
		Result.localError("NOT_FOUND", `member {id} is not on the blacklist`),
		{ status = 0, attempts = list.attempts, idempotencyKey = ctx.key }
	)
end

return Client
