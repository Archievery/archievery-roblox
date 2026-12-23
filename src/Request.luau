--!strict

local Idempotency = require("./Idempotency")
local Log = require("./Log")
local Platform = require("./Platform")
local RateLimiter = require("./RateLimiter")
local Result = require("./Result")
local Shutdown = require("./Shutdown")
local Types = require("./Types")
local Validate = require("./Validate")

type ApiError = Types.ApiError
type Resolved = Types.Resolved
type Result<T> = Types.Result<T>

local Request = {}

export type Handle = {
	name: string,
	scope: string,
	budget: string,
	isRemoved: () -> boolean,
	authorization: () -> (any?, ApiError?),
}

export type Spec = {
	method: string,
	path: string,
	query: { { string } }?,
	body: { [string]: any }?,
	kind: "read" | "write",
	cost: number,
	clanId: string?,
	deadlineAt: number?,
	reportKey: string?,
}

local POLL_DELAYS = { 1, 2, 4, 8, 15 }
local LEASE_GRACE = 15
local CLAIM_MEMORY = 600

local DETERMINISTIC: { [string]: boolean } = {
	PAYLOAD_TOO_LARGE = true,
}

local ALWAYS_WARN: { [string]: string } = {
	INVALID_API_KEY = "The API key was refused. Keys imported from Archievery v2 do not work on v3: create a new key in the dashboard.",
	API_KEY_DISABLED = "This API key is switched off in the dashboard.",
	API_KEY_CLAN_MISMATCH = "This key belongs to a different clan than the one requested.",
	RENAME_REQUIRED = "The clan must choose a new name in the dashboard before anything else can change.",
	OWNER_REVIEW_REQUIRED = "The clan's ownership is under review; changes are paused.",
}

local claims: { [string]: number } = {}
local claimOrder: { { id: string, at: number } } = {}

local function pruneClaims(now: number)
	while #claimOrder > 0 and claimOrder[1].at < now - CLAIM_MEMORY do
		local old = table.remove(claimOrder, 1) :: { id: string, at: number }
		if claims[old.id] == old.at then
			claims[old.id] = nil
		end
	end
end

local function claimOf(id: string): number?
	local now = Platform.get().clock()
	pruneClaims(now)
	local at = claims[id]
	if at and at < now - CLAIM_MEMORY then
		return nil
	end
	return at
end

local function recordClaim(id: string, sentAt: number)
	local known = claimOf(id)
	if known and known <= sentAt then
		return
	end
	claims[id] = sentAt
	table.insert(claimOrder, { id = id, at = sentAt })
end

local function forgetClaim(id: string, at: number?)
	if at == nil or claims[id] == at then
		claims[id] = nil
	end
end

local NULL_JSON = '"' .. Validate.NULL .. '"'

function Request.encodeBody(body: { [string]: any }): string
	local encoded = Platform.get().jsonEncode(body)
	return (string.gsub(encoded, NULL_JSON, "null"))
end

function Request.queryString(query: { { string } }?): string
	if query == nil or #query == 0 then
		return ""
	end
	local platform = Platform.get()
	local parts = table.create(#query)
	for _, pair in query do
		table.insert(parts, platform.urlEncode(pair[1]) .. "=" .. platform.urlEncode(pair[2]))
	end
	return "?" .. table.concat(parts, "&")
end

type ThrowClass = "notSent" | "maybeSent" | "disabled" | "config" | "unknown"

local NOT_SENT = { "exceeded limit", "dnsresolve", "connectfail", "toomanyoutstanding" }
local MAYBE_SENT = {
	"timedout",
	"timed out",
	"netfail",
	"connectionclosed",
	"serverprotocolerror",
	"inactivitytimeout",
	"aborted",
}
local CONFIG = {
	"invalidurl",
	"unallowed",
	"not allowed",
	"capabilit",
	"secret",
	"trust",
	"sslverificationfail",
	"toomanyredirects",
	"invalidredirect",
	"blocked",
}

local function contains(text: string, needles: { string }): boolean
	for _, needle in needles do
		if string.find(text, needle, 1, true) then
			return true
		end
	end
	return false
end

function Request.classifyThrow(message: string): ThrowClass
	local lower = string.lower(message)
	if string.find(lower, "not enabled", 1, true) then
		return "disabled"
	elseif contains(lower, NOT_SENT) then
		return "notSent"
	elseif contains(lower, MAYBE_SENT) then
		return "maybeSent"
	elseif contains(lower, CONFIG) then
		return "config"
	end
	return "unknown"
end

local function lowerHeaders(headers: { [string]: string }?): { [string]: string }
	local out = {}
	if headers then
		for name, value in headers do
			out[string.lower(name)] = value
		end
	end
	return out
end

local function errorFrom(status: number, body: any, headers: { [string]: string }, statusMessage: string?): ApiError
	local fields: { [string]: any } = { status = status }
	if type(body) == "table" then
		fields.code = if type(body.code) == "string" then body.code else `HTTP_{status}`
		fields.message = if type(body.message) == "string" then body.message else `HTTP {status}`
		for _, name in { "grant", "feature", "reason", "banReference", "appeal" } do
			if type(body[name]) == "string" then
				fields[name] = body[name]
			end
		end
		if type(body.issues) == "table" then
			fields.issues = body.issues
		end
		fields.body = body
	else
		fields.code = "HTTP_ERROR"
		fields.message =
			`HTTP {status}{if statusMessage and statusMessage ~= "" then " " .. statusMessage else ""} with no JSON body`
	end
	local retryAfter = tonumber(headers["retry-after"])
	if retryAfter then
		fields.retryAfter = retryAfter
	end
	return Result.error(fields)
end

function Request.withAmbiguity(err: ApiError, safeToResend: boolean): ApiError
	if err.ambiguous then
		return err
	end
	local copy = table.clone(err) :: any
	copy.ambiguous = true
	copy.safeToResend = safeToResend
	return Result.error(copy)
end

local function issueNames(issues: any): string
	if type(issues) ~= "table" then
		return ""
	end
	local names = {}
	for name in issues do
		table.insert(names, tostring(name))
	end
	table.sort(names)
	return " [" .. table.concat(names, ", ") .. "]"
end

--send
local function run(handle: Handle, spec: Spec, settings: Resolved, baseKey: string?, deadlineAt: number): Result<any>
	local platform = Platform.get()
	local isWrite = spec.kind == "write"
	local keyed = isWrite and baseKey ~= nil
	local reportKey = spec.reportKey or baseKey
	local retries = settings.retries
	local rateLimit = settings.rateLimit
	local verbose = settings.verbose
	local url = settings.baseUrl .. spec.path .. Request.queryString(spec.query)
	local body = if spec.body then Request.encodeBody(spec.body) else nil

	local generation = 0
	local currentKey = baseKey
	local counted = 0
	local attempts = 0
	local freeSend = false
	local polling = false
	local pollIndex = 0
	local uncertain = false
	local claimDropped = false
	local inProgress = false
	local lastError: ApiError? = nil
	local lastStatus = 0
	local lastReplayed = false
	local isChunk = spec.reportKey ~= nil and spec.reportKey ~= baseKey

	local function claimId(): string
		return `{handle.budget}|{spec.method}|{spec.path}|{currentKey}`
	end

	local function claimAt(): number?
		return if keyed then claimOf(claimId()) else nil
	end

	local function windowOpen(): boolean
		local at = claimAt()
		return at ~= nil and platform.clock() < at + retries.inProgressWindow
	end

	local function finish(err: ApiError): Result<any>
		local final = err
		if isWrite and uncertain then
			final = Request.withAmbiguity(err, keyed and not claimDropped and windowOpen())
		end
		if final.ambiguous then
			local check = "check the result first (for example with getMember)"
			local kind, advice
			if not keyed then
				kind, advice =
					"unkeyed", "It was sent without an idempotency key, so sending it again could apply it twice."
			elseif final.safeToResend and isChunk then
				kind, advice =
					"batch",
					`Send the whole batch again right away, unchanged and in the same order, with idempotencyKey = "{reportKey}": that replays what applied. Sending only some of its members with that key is a new request and could apply them twice.`
			elseif final.safeToResend then
				kind, advice =
					"resend",
					`Send it again right away with idempotencyKey = "{reportKey}" to find out without applying it twice.`
			elseif claimDropped then
				kind, advice =
					"dropped",
					`The server answered with an error and did not keep its idempotency key, so sending it again could apply it twice: {check}.`
			elseif inProgress then
				kind, advice =
					"running",
					`It is still running on the server, so sending it again could apply it twice: {check} later.`
			else
				kind, advice =
					"expired",
					`Its idempotency key no longer protects a resend (the server holds an unfinished attempt for only 120 s), so sending it again could apply it twice: {check}.`
			end
			Log.warnOnce(
				handle.name,
				"AMBIGUOUS:" .. kind,
				`{spec.method} {spec.path} may or may not have applied ({final.code}). {advice}`
			)
		end
		return Result.fail(final, {
			status = if final.status > 0 then final.status else lastStatus,
			attempts = attempts,
			replayed = lastReplayed,
			idempotencyKey = reportKey,
		})
	end

	local function stopLocal(code: string, message: string): Result<any>
		if lastError and code == "DEADLINE_EXCEEDED" then
			return finish(lastError)
		end
		return finish(Result.localError(code, message))
	end

	local function resendBy(): number?
		if keyed and (uncertain or polling) then
			local at = claimAt()
			return if at then at + retries.inProgressWindow else -math.huge
		end
		return nil
	end

	local function insideWindow(delay: number): boolean
		local at = claimAt()
		return at ~= nil and platform.clock() + delay < at + retries.inProgressWindow
	end

	local function sleepUntil(target: number): boolean
		while true do
			local now = platform.clock()
			if now >= target or handle.isRemoved() then
				return true
			end
			if target >= Shutdown.capDeadline(deadlineAt) then
				return false
			end
			Shutdown.sleep(target - now, handle.scope)
		end
	end

	local function retryAfterDelay(err: ApiError, delay: number?): Result<any>?
		if not retries.enabled then
			return finish(err)
		end
		if counted >= retries.maxAttempts then
			Log.warnOnce(
				handle.name,
				"RETRIES_EXHAUSTED",
				`{spec.method} {spec.path} failed after {attempts} attempts: {err.code}: {err.message}`
			)
			return finish(err)
		end
		local wait = delay or platform.random() * math.min(retries.maxDelay, retries.baseDelay * 2 ^ (counted - 1))
		local target = platform.clock() + wait
		if target >= Shutdown.capDeadline(deadlineAt) then
			return finish(err)
		end
		Log.verbose(verbose, handle.name, `retrying {spec.method} {spec.path} in {string.format("%.2f", wait)}s`)
		if not sleepUntil(target) then
			return finish(err)
		end
		return nil
	end

	local function removed(): Result<any>
		return finish(Result.localError("KEY_REMOVED", `the key "{handle.name}" was removed`))
	end

	while true do
		local cap = Shutdown.capDeadline(deadlineAt)
		if handle.isRemoved() then
			return removed()
		end
		local now = platform.clock()
		if now >= cap then
			return stopLocal("DEADLINE_EXCEEDED", `{spec.method} {spec.path} ran out of time`)
		end
		local by = resendBy()
		if by and now >= by then
			return finish(lastError or Result.localError("DEADLINE_EXCEEDED", "the resend window closed"))
		end
		local sendBy = if by then math.min(cap, by) else cap

		local authorization, authError = handle.authorization()
		if authorization == nil then
			return finish(authError or Result.localError("SECRET_NOT_FOUND", "no credential"))
		end

		local left = sendBy - platform.clock() - 1
		local granted, code = RateLimiter.acquire({
			scope = handle.scope,
			budget = handle.budget,
			clanId = spec.clanId,
			cost = if polling then 0 else spec.cost,
			enabled = rateLimit.enabled,
			requestsPerKey = rateLimit.requestsPerKey,
			memberWritesPerKey = rateLimit.memberWritesPerKey,
			robloxPerMinute = settings.robloxPerMinute,
			requestsPerClan = settings.requestsPerClan,
			memberWritesPerClan = settings.memberWritesPerClan,
			maxWait = math.min(rateLimit.maxWait, left),
			deadlineBound = left < rateLimit.maxWait,
		})
		if not granted then
			if code == "KEY_REMOVED" then
				return removed()
			elseif code == "DEADLINE_EXCEEDED" then
				return stopLocal(
					"DEADLINE_EXCEEDED",
					`{spec.method} {spec.path} ran out of time waiting for the rate limit`
				)
			end
			Log.verbose(verbose, handle.name, `LOCAL_RATE_LIMITED: {spec.method} {spec.path}`)
			return finish(
				Result.localError(
					"LOCAL_RATE_LIMITED",
					`waited the most allowed (rateLimit.maxWait = {rateLimit.maxWait}s) for the rate limit`
				)
			)
		end

		local permit = RateLimiter.acquirePermit(settings.maxConcurrent, sendBy - platform.clock())
		if permit == nil then
			return stopLocal("DEADLINE_EXCEEDED", `{spec.method} {spec.path} ran out of time waiting to send`)
		end
		local held = permit :: RateLimiter.Permit
		if handle.isRemoved() then
			RateLimiter.releasePermit(held)
			return removed()
		end
		now = platform.clock()
		by = resendBy()
		if by and now >= by then
			RateLimiter.releasePermit(held)
			return finish(lastError or Result.localError("DEADLINE_EXCEEDED", "the resend window closed"))
		end
		left = Shutdown.capDeadline(deadlineAt) - now
		if left < 1 then
			RateLimiter.releasePermit(held)
			return stopLocal("DEADLINE_EXCEEDED", `{spec.method} {spec.path} ran out of time`)
		end

		local headers: { [string]: any } = {
			Authorization = authorization,
			Accept = "application/json",
		}
		if body then
			headers["Content-Type"] = "application/json"
		end
		if keyed then
			headers["Idempotency-Key"] = currentKey
		end
		local kindTimeout = if isWrite then settings.timeout.write else settings.timeout.read
		local timeout = math.clamp(math.floor(math.min(kindTimeout, left)), 1, 110)
		RateLimiter.holdPermit(held, timeout + LEASE_GRACE)

		attempts += 1
		if freeSend then
			freeSend = false
		else
			counted += 1
		end
		polling = false
		local sentAt = platform.now()
		local started = platform.clock()
		local prior: number? = nil
		local ownClaim: number? = nil
		if keyed then
			prior = claimAt()
			if prior == nil then
				ownClaim = started
				recordClaim(claimId(), started)
			end
		end
		local function notClaimed()
			if ownClaim then
				forgetClaim(claimId(), ownClaim)
			end
		end
		local ok, response = pcall(
			platform.request,
			{
				Url = url,
				Method = spec.method,
				Headers = headers,
				Body = body,
				Timeout = timeout,
			} :: Types.HttpRequest
		)
		RateLimiter.releasePermit(held)
		claimDropped = false
		inProgress = false
		local ms = math.floor((platform.clock() - started) * 1000 + 0.5)
		local keyNote = if keyed then ` key={currentKey}` else ""

		if not ok then
			--no http answer
			local message = tostring(response)
			local class = Request.classifyThrow(message)
			Log.verbose(
				verbose,
				handle.name,
				`{spec.method} {spec.path} -> {message} in {ms}ms (attempt {attempts}{keyNote})`
			)
			lastStatus = 0
			lastReplayed = false
			if class == "disabled" then
				local err = Result.localError(
					"HTTP_DISABLED",
					"HTTP requests are off for this experience. Turn on Game Settings > Security > Allow HTTP Requests."
				)
				Log.warnOnce(handle.name, "HTTP_DISABLED", err.message)
				notClaimed()
				return finish(err)
			end
			local err = Result.localError("HTTP_ERROR", message)
			lastError = err
			if class == "notSent" then
				notClaimed()
				local stop = retryAfterDelay(err, nil)
				if stop then
					return stop
				end
			elseif class == "maybeSent" then
				if not isWrite then
					local stop = retryAfterDelay(err, nil)
					if stop then
						return stop
					end
				elseif keyed then
					uncertain = true
					local delay = platform.random()
						* math.min(retries.maxDelay, retries.baseDelay * 2 ^ math.max(0, counted - 1))
					if not insideWindow(delay) then
						return finish(err)
					end
					local stop = retryAfterDelay(err, delay)
					if stop then
						return stop
					end
				else
					uncertain = true
					return finish(err)
				end
			else
				Log.warnOnce(handle.name, "HTTP_ERROR:" .. class, `{spec.method} {spec.path} failed: {message}`)
				if class == "unknown" and isWrite then
					uncertain = true
				else
					notClaimed()
				end
				return finish(err)
			end
			continue
		end

		--http answers
		local status = response.StatusCode
		local responseHeaders = lowerHeaders(response.Headers)
		local replayed = responseHeaders["idempotent-replay"] == "true"
		lastStatus = status
		lastReplayed = replayed

		local remaining = tonumber(responseHeaders["ratelimit-remaining"])
		local reset = tonumber(responseHeaders["ratelimit-reset"])
		if remaining and reset then
			RateLimiter.sync(handle.budget, sentAt, remaining, reset)
		end

		local decoded: any = nil
		if response.Body and response.Body ~= "" then
			local decodedOk, value = pcall(platform.jsonDecode, response.Body)
			if decodedOk and type(value) == "table" then
				decoded = value
			end
		end

		if status >= 200 and status < 300 then
			Log.verbose(
				verbose,
				handle.name,
				`{spec.method} {spec.path} -> {status} in {ms}ms (attempt {attempts}{keyNote}{if replayed
					then ", replayed"
					else ""})`
			)
			if decoded == nil or decoded.success == false then
				uncertain = isWrite
				return finish(Result.error({
					code = "DECODE_ERROR",
					message = `HTTP {status} but the body was not the expected JSON`,
					status = status,
				}))
			end
			return Result.ok(decoded, {
				status = status,
				attempts = attempts,
				replayed = replayed,
				idempotencyKey = reportKey,
			})
		end

		local err = errorFrom(status, decoded, responseHeaders, response.StatusMessage)
		lastError = err
		Log.verbose(
			verbose,
			handle.name,
			`{spec.method} {spec.path} -> {status} {err.code}: {err.message}{issueNames(err.issues)} in {ms}ms (attempt {attempts}{keyNote}{if replayed
				then ", replayed"
				else ""})`
		)

		if status == 429 then
			if keyed and replayed then
				uncertain = false
				generation += 1
				if generation > Idempotency.MAX_GENERATION then
					return finish(Result.error({
						code = "IDEMPOTENCY_KEY_EXHAUSTED",
						message = `every derived key of "{reportKey}" holds a stored 429; call again later with a new idempotencyKey`,
						status = 429,
					}))
				end
				currentKey = Idempotency.generation(baseKey :: string, generation)
				freeSend = true
				Log.verbose(verbose, handle.name, `stored 429 replayed; moving to idempotency key {currentKey}`)
				continue
			end
			notClaimed()
			local retryAfter = err.retryAfter or 1
			if retryAfter > retries.maxRetryAfter then
				return finish(err)
			end
			local delay = retryAfter + platform.random() * 0.5
			if keyed and uncertain and not insideWindow(delay) then
				return finish(err)
			end
			local stop = retryAfterDelay(err, delay)
			if stop then
				return stop
			end
			continue
		end

		if status == 409 and err.code == "IDEMPOTENCY_IN_PROGRESS" then
			notClaimed()
			uncertain = true
			inProgress = true
			local claimed = claimAt()
			if not retries.enabled or prior == nil or claimed == nil then
				return finish(err)
			end
			pollIndex += 1
			local delay = POLL_DELAYS[math.min(pollIndex, #POLL_DELAYS)]
			local lastPoll = (claimed :: number) + retries.inProgressWindow - 1
			local nextAt = math.min(platform.clock() + delay, lastPoll)
			if nextAt - platform.clock() < 0.5 or nextAt >= Shutdown.capDeadline(deadlineAt) then
				return finish(err)
			end
			Log.verbose(
				verbose,
				handle.name,
				`still running on the server; checking again in {string.format("%.1f", nextAt - platform.clock())}s`
			)
			if not sleepUntil(nextAt) then
				return finish(err)
			end
			freeSend = true
			polling = true
			continue
		end

		if status >= 500 then
			if not isWrite then
				local stop = retryAfterDelay(err, nil)
				if stop then
					return stop
				end
				continue
			end
			uncertain = true
			if decoded ~= nil or not keyed then
				claimDropped = decoded ~= nil
				if claimDropped and keyed then
					forgetClaim(claimId(), nil)
				end
				return finish(err)
			end
			local delay = platform.random()
				* math.min(retries.maxDelay, retries.baseDelay * 2 ^ math.max(0, counted - 1))
			if not insideWindow(delay) then
				return finish(err)
			end
			local stop = retryAfterDelay(err, delay)
			if stop then
				return stop
			end
			continue
		end

		if replayed or DETERMINISTIC[err.code] then
			uncertain = false
		end
		local warning = ALWAYS_WARN[err.code]
		if warning then
			Log.warnOnce(handle.name, err.code, warning)
		elseif err.code == "MISSING_GRANT" then
			Log.warnOnce(
				handle.name,
				err.code .. ":" .. tostring(err.grant),
				`This key lacks the {err.grant or "required"} grant: turn it on for the key in the dashboard.`
			)
		elseif err.code == "BANNED" then
			Log.warnOnce(
				handle.name,
				err.code,
				`This clan or key is banned (reference {err.banReference or "unknown"}). {err.appeal or ""}`
			)
		end
		return finish(err)
	end
end

function Request.send(handle: Handle, spec: Spec, settings: Resolved, headerKey: string?): Result<any>
	local platform = Platform.get()
	local deadlineAt = spec.deadlineAt
		or platform.clock() + (if spec.kind == "write" then settings.deadline.write else settings.deadline.read)
	local token = Shutdown.enter(deadlineAt + LEASE_GRACE)
	local ok, result = pcall(run, handle, spec, settings, headerKey, deadlineAt)
	Shutdown.leave(token)
	if ok then
		return result
	end
	return Result.fail(
		Result.localError("HTTP_ERROR", `unexpected error: {tostring(result)}`),
		{ idempotencyKey = spec.reportKey or headerKey }
	)
end

Request.LEASE_GRACE = LEASE_GRACE

return Request
