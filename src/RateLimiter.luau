--!strict

local Platform = require("./Platform")

local RateLimiter = {}

local WINDOW = 60

type Hint = { expires: number, remaining: number }

type Bucket = {
	kind: "fixed" | "sliding",
	capacity: number,
	-- fixed
	window: number,
	used: number,
	hint: Hint?,
	sends: { number }?,
	-- sliding
	log: { number },
}

type Need = { bucket: Bucket, cost: number }

type Waiter = {
	thread: thread,
	needs: { Need },
	scope: string,
	done: boolean,
	waiting: boolean,
	timer: thread?,
	giveUpAt: number,
	failCode: string,
	ok: boolean,
	code: string?,
}

local function isDead(thread: thread): boolean
	return coroutine.status(thread) == "dead"
end

local buckets: { [string]: Bucket } = {}
local queue: { Waiter } = {}
local scanTimer: thread? = nil
local scanAt = math.huge

local function newFixed(capacity: number, trackSends: boolean): Bucket
	return {
		kind = "fixed",
		capacity = capacity,
		window = -1,
		used = 0,
		hint = nil,
		sends = if trackSends then {} else nil,
		log = {},
	}
end

local function newSliding(capacity: number): Bucket
	return { kind = "sliding", capacity = capacity, window = -1, used = 0, hint = nil, sends = nil, log = {} }
end

local function bucketFor(id: string, kind: "fixed" | "sliding", capacity: number, trackSends: boolean): Bucket
	local bucket = buckets[id]
	if bucket == nil then
		bucket = if kind == "fixed" then newFixed(capacity, trackSends) else newSliding(capacity)
		buckets[id] = bucket
	end
	local b = bucket :: Bucket
	b.capacity = capacity
	return b
end

local function rollFixed(bucket: Bucket, now: number)
	local window = math.floor(now / WINDOW)
	if window ~= bucket.window then
		bucket.window = window
		bucket.used = 0
	end
end

local function pruneSliding(bucket: Bucket, now: number)
	local log = bucket.log
	local cut = 0
	for i, at in log do
		if at > now - WINDOW then
			break
		end
		cut = i
	end
	if cut > 0 then
		table.move(log, cut + 1, #log, 1)
		for i = #log - cut + 1, #log do
			log[i] = nil
		end
	end
end

local function room(bucket: Bucket, cost: number, now: number): (boolean, number)
	if bucket.kind == "sliding" then
		pruneSliding(bucket, now)
		if #bucket.log + cost <= bucket.capacity or #bucket.log == 0 then
			return true, 0
		end
		return false, math.max(0.05, bucket.log[1] + WINDOW - now)
	end

	rollFixed(bucket, now)
	local wait = 0
	-- A cost bigger than the whole budget still goes through, alone, in a fresh window.
	local localOk = bucket.used + cost <= bucket.capacity or bucket.used == 0
	if not localOk then
		wait = (bucket.window + 1) * WINDOW - now
	end
	local hint = bucket.hint
	if hint and now < hint.expires and hint.remaining < cost then
		wait = math.max(wait, hint.expires - now)
	end
	if wait > 0 then
		return false, math.max(0.05, wait)
	end
	return true, 0
end

local function consume(bucket: Bucket, cost: number, now: number)
	if bucket.kind == "sliding" then
		for _ = 1, cost do
			table.insert(bucket.log, now)
		end
		return
	end
	rollFixed(bucket, now)
	bucket.used += cost
	local hint = bucket.hint
	if hint and now < hint.expires then
		hint.remaining -= cost
	end
	local sends = bucket.sends
	if sends then
		table.insert(sends, now)
		while #sends > 0 and sends[1] < now - 2 * WINDOW do
			table.remove(sends, 1)
		end
	end
end

local function wake(waiter: Waiter, ok: boolean, code: string?)
	if waiter.done then
		return
	end
	waiter.done = true
	waiter.ok = ok
	waiter.code = code
	local timer = waiter.timer
	if timer then
		waiter.timer = nil
		Platform.get().cancel(timer)
	end
	if waiter.waiting then
		Platform.get().deferResume(waiter.thread)
	end
end

local function removeFromQueue(waiter: Waiter)
	local index = table.find(queue, waiter)
	if index then
		table.remove(queue, index)
	end
end

local scan: () -> ()

local function schedule(seconds: number)
	local platform = Platform.get()
	local now = platform.now()
	local at = now + seconds
	if scanTimer and at >= scanAt and now < scanAt + 1 then
		return
	end
	if scanTimer then
		platform.cancel(scanTimer)
	end
	scanAt = at
	scanTimer = platform.delay(seconds, function()
		scanTimer = nil
		scanAt = math.huge
		scan()
	end)
end

scan = function()
	local now = Platform.get().now()
	local blocked: { [Bucket]: boolean } = {}
	local nextWake = math.huge
	local i = 1
	while i <= #queue do
		local waiter = queue[i]
		if isDead(waiter.thread) then
			table.remove(queue, i)
			waiter.done = true
			if waiter.timer then
				Platform.get().cancel(waiter.timer)
				waiter.timer = nil
			end
			continue
		end
		local go = true
		for _, need in waiter.needs do
			if blocked[need.bucket] then
				go = false
				break
			end
		end
		if go then
			for _, need in waiter.needs do
				local ok, wait = room(need.bucket, need.cost, now)
				if not ok then
					go = false
					blocked[need.bucket] = true
					nextWake = math.min(nextWake, wait)
				end
			end
		end
		if go then
			for _, need in waiter.needs do
				consume(need.bucket, need.cost, now)
			end
			table.remove(queue, i)
			wake(waiter, true, nil)
		else
			i += 1
		end
	end
	if #queue > 0 and nextWake < math.huge then
		schedule(nextWake)
	elseif #queue == 0 and scanTimer then
		Platform.get().cancel(scanTimer)
		scanTimer = nil
		scanAt = math.huge
	end
end

local function ownWait(needs: { Need }, now: number): number
	local longest = 0
	for _, need in needs do
		local ok, wait = room(need.bucket, need.cost, now)
		if not ok then
			longest = math.max(longest, wait)
		end
	end
	return longest
end

local function armWaiter(waiter: Waiter)
	local platform = Platform.get()
	local left = waiter.giveUpAt - platform.clock()
	local check = math.max(2, ownWait(waiter.needs, platform.now()))
	waiter.timer = platform.delay(math.max(0, math.min(left, check)), function()
		waiter.timer = nil
		if waiter.done then
			return
		end
		if platform.clock() >= waiter.giveUpAt then
			removeFromQueue(waiter)
			wake(waiter, false, waiter.failCode)
			scan()
			return
		end
		scan()
		if not waiter.done then
			armWaiter(waiter)
		end
	end)
end

export type AcquireSpec = {
	scope: string,
	budget: string,
	clanId: string?,
	cost: number,
	enabled: boolean,
	requestsPerKey: number,
	memberWritesPerKey: number,
	robloxPerMinute: number,
	requestsPerClan: number,
	memberWritesPerClan: number,
	maxWait: number,
	deadlineBound: boolean,
}

local function needsFor(spec: AcquireSpec): { Need }
	local needs: { Need } = {
		{ bucket = bucketFor("kr:" .. spec.budget, "fixed", spec.requestsPerKey, true), cost = 1 },
	}
	if spec.cost > 0 then
		table.insert(
			needs,
			{ bucket = bucketFor("km:" .. spec.budget, "fixed", spec.memberWritesPerKey, false), cost = spec.cost }
		)
	end
	if spec.clanId then
		local clan = string.lower(spec.clanId)
		table.insert(needs, { bucket = bucketFor("cr:" .. clan, "fixed", spec.requestsPerClan, false), cost = 1 })
		if spec.cost > 0 then
			table.insert(
				needs,
				{ bucket = bucketFor("cm:" .. clan, "fixed", spec.memberWritesPerClan, false), cost = spec.cost }
			)
		end
	end
	table.insert(needs, { bucket = bucketFor("roblox", "sliding", spec.robloxPerMinute, false), cost = 1 })
	return needs
end

function RateLimiter.acquire(spec: AcquireSpec): (boolean, string?, number)
	local platform = Platform.get()
	local needs = needsFor(spec)
	local started = platform.clock()

	if not spec.enabled then
		local now = platform.now()
		for _, need in needs do
			consume(need.bucket, need.cost, now)
		end
		return true, nil, 0
	end

	local failCode = if spec.deadlineBound then "DEADLINE_EXCEEDED" else "LOCAL_RATE_LIMITED"
	local waiter: Waiter = {
		thread = platform.running(),
		needs = needs,
		scope = spec.scope,
		done = false,
		waiting = false,
		timer = nil,
		giveUpAt = started + spec.maxWait,
		failCode = failCode,
		ok = false,
		code = nil,
	}
	table.insert(queue, waiter)
	scan()
	if waiter.done then
		return waiter.ok, waiter.code, 0
	end

	if spec.maxWait <= 0 or ownWait(needs, platform.now()) > spec.maxWait then
		removeFromQueue(waiter)
		waiter.done = true
		scan()
		return false, failCode, 0
	end

	armWaiter(waiter)
	waiter.waiting = true
	platform.yield()
	return waiter.ok, waiter.code, platform.clock() - started
end

function RateLimiter.sync(budget: string, sentAt: number, remaining: number, reset: number)
	local bucket = buckets["kr:" .. budget]
	if bucket == nil then
		return
	end
	local now = Platform.get().now()
	local expires = sentAt + reset
	if expires <= now then
		return
	end
	local later = 0
	for _, at in bucket.sends or {} do
		if at > sentAt then
			later += 1
		end
	end
	local candidate = remaining - later
	local hint = bucket.hint
	if hint and now < hint.expires and math.abs(hint.expires - expires) < 2 then
		if candidate < hint.remaining then
			hint.remaining = candidate
		end
	elseif hint == nil or now >= hint.expires or expires > hint.expires then
		bucket.hint = { expires = expires, remaining = candidate }
	end
end

function RateLimiter.removeScope(scope: string)
	local snapshot = {}
	for _, waiter in queue do
		if waiter.scope == scope then
			table.insert(snapshot, waiter)
		end
	end
	for _, waiter in snapshot do
		removeFromQueue(waiter)
		wake(waiter, false, "KEY_REMOVED")
	end
	if #snapshot > 0 then
		scan()
	end
end

function RateLimiter.capWaits(seconds: number)
	local platform = Platform.get()
	local capAt = platform.clock() + math.max(0, seconds)
	for _, waiter in table.clone(queue) do
		if not waiter.done and capAt < waiter.giveUpAt then
			waiter.giveUpAt = capAt
			waiter.failCode = "DEADLINE_EXCEEDED"
			if waiter.timer then
				platform.cancel(waiter.timer)
				waiter.timer = nil
			end
			if waiter.waiting then
				armWaiter(waiter)
			end
		end
	end
end

function RateLimiter.queued(): number
	return #queue
end

local GRANT_LEASE = 5
local HOLDER_CHECK = 5

export type Permit = { thread: thread, expires: number, released: boolean }
type PermitWaiter = { thread: thread, done: boolean, timer: thread?, giveUpAt: number }

local holders: { [Permit]: boolean } = {}
local inUse = 0
local limit = 8
local permitQueue: { PermitWaiter } = {}

local function newPermit(holder: thread): Permit
	local permit: Permit = { thread = holder, expires = Platform.get().clock() + GRANT_LEASE, released = false }
	holders[permit] = true
	inUse += 1
	return permit
end

local function grantNext(): boolean
	local platform = Platform.get()
	while #permitQueue > 0 do
		local waiter = table.remove(permitQueue, 1) :: PermitWaiter
		if not waiter.done and not isDead(waiter.thread) then
			waiter.done = true
			if waiter.timer then
				platform.cancel(waiter.timer)
				waiter.timer = nil
			end
			platform.deferResume(waiter.thread, newPermit(waiter.thread))
			return true
		end
	end
	return false
end

local function reclaim()
	local now = Platform.get().clock()
	for permit in holders do
		if permit.expires <= now or isDead(permit.thread) then
			permit.released = true
			holders[permit] = nil
			inUse -= 1
		end
	end
	while inUse < limit do
		if not grantNext() then
			break
		end
	end
end

local function earliestLease(): number
	local earliest = math.huge
	for permit in holders do
		earliest = math.min(earliest, permit.expires)
	end
	return earliest
end

function RateLimiter.acquirePermit(maxConcurrent: number, maxWait: number): Permit?
	limit = maxConcurrent
	reclaim()
	if inUse < maxConcurrent and #permitQueue == 0 then
		return newPermit(Platform.get().running())
	end
	if maxWait <= 0 then
		return nil
	end
	local platform = Platform.get()
	local waiter: PermitWaiter = {
		thread = platform.running(),
		done = false,
		timer = nil,
		giveUpAt = platform.clock() + maxWait,
	}
	table.insert(permitQueue, waiter)
	local function arm()
		local now = platform.clock()
		local at = math.min(waiter.giveUpAt, earliestLease(), now + HOLDER_CHECK)
		waiter.timer = platform.delay(math.max(0, at - now), function()
			waiter.timer = nil
			if waiter.done then
				return
			end
			reclaim()
			if waiter.done then
				return
			end
			if platform.clock() >= waiter.giveUpAt then
				waiter.done = true
				local index = table.find(permitQueue, waiter)
				if index then
					table.remove(permitQueue, index)
				end
				platform.deferResume(waiter.thread, nil)
			else
				arm()
			end
		end)
	end
	arm()
	return platform.yield()
end

function RateLimiter.holdPermit(permit: Permit, seconds: number)
	permit.expires = math.max(permit.expires, Platform.get().clock() + seconds)
end

function RateLimiter.releasePermit(permit: Permit)
	if permit.released then
		return
	end
	permit.released = true
	if holders[permit] then
		holders[permit] = nil
		inUse -= 1
	end
	reclaim()
end

return RateLimiter
