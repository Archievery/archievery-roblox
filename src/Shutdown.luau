--!strict

local Platform = require("./Platform")
local RateLimiter = require("./RateLimiter")

local Shutdown = {}

export type Token = { thread: thread, leaseUntil: number, done: boolean }

local tokens: { [Token]: boolean } = {}
local closing = false
local closeAt = math.huge

type Sleeper = { thread: thread, done: boolean, timer: thread?, scope: string? }
local sleepers: { [Sleeper]: boolean } = {}

type FlushWaiter = { thread: thread, done: boolean, timer: thread? }
local flushWaiters: { FlushWaiter } = {}

local installed = false

-- How often flush() looks for calls whose thread was killed while it waited.
local HOLDER_CHECK = 5

local function isDead(thread: thread): boolean
	return coroutine.status(thread) == "dead"
end

--Drops lapsed tokens
--returns how many calls are still running and when the next lease ends.
local function live(): (number, number)
	local now = Platform.get().clock()
	local count, earliest = 0, math.huge
	for token in tokens do
		if token.done or isDead(token.thread) or token.leaseUntil <= now then
			token.done = true
			tokens[token] = nil
		else
			count += 1
			earliest = math.min(earliest, token.leaseUntil)
		end
	end
	return count, earliest
end

local function wakeFlushers()
	local platform = Platform.get()
	local waiting = flushWaiters
	flushWaiters = {}
	for _, waiter in waiting do
		if not waiter.done then
			waiter.done = true
			if waiter.timer then
				platform.cancel(waiter.timer)
				waiter.timer = nil
			end
			platform.deferResume(waiter.thread)
		end
	end
end

function Shutdown.enter(leaseUntil: number): Token
	local token: Token = { thread = Platform.get().running(), leaseUntil = leaseUntil, done = false }
	tokens[token] = true
	return token
end

--safe to multi-call
function Shutdown.leave(token: Token)
	if token.done then
		return
	end
	token.done = true
	tokens[token] = nil
	if live() == 0 then
		wakeFlushers()
	end
end

function Shutdown.active(): number
	return (live())
end

function Shutdown.isClosing(): boolean
	return closing
end

function Shutdown.capDeadline(at: number): number
	return math.min(at, closeAt)
end

--seconds
function Shutdown.sleep(seconds: number, scope: string?)
	if seconds <= 0 then
		return
	end
	local platform = Platform.get()
	local sleeper: Sleeper = { thread = platform.running(), done = false, timer = nil, scope = scope }
	sleepers[sleeper] = true
	sleeper.timer = platform.delay(seconds, function()
		sleeper.timer = nil
		if not sleeper.done then
			sleeper.done = true
			sleepers[sleeper] = nil
			platform.resume(sleeper.thread)
		end
	end)
	platform.yield()
end

local function wakeSleepers(scope: string?)
	local platform = Platform.get()
	for sleeper in table.clone(sleepers) do
		if sleeper.done or isDead(sleeper.thread) then
			sleepers[sleeper] = nil
		elseif scope == nil or sleeper.scope == scope then
			sleeper.done = true
			sleepers[sleeper] = nil
			if sleeper.timer then
				platform.cancel(sleeper.timer)
				sleeper.timer = nil
			end
			platform.deferResume(sleeper.thread)
		end
	end
end

function Shutdown.wakeScope(scope: string)
	wakeSleepers(scope)
end

function Shutdown.flush(timeout: number?): boolean
	local platform = Platform.get()
	local giveUpAt = if timeout ~= nil then platform.clock() + math.max(0, timeout) else math.huge
	local waited = false
	while true do
		local count, nextLease = live()
		if count == 0 then
			if not waited then
				return true
			end
			platform.deferResume(platform.running())
			platform.yield()
			count, nextLease = live()
			if count == 0 then
				return true
			end
		end
		local now = platform.clock()
		if now >= giveUpAt then
			return false
		end
		local wakeAt = math.min(giveUpAt, nextLease, now + HOLDER_CHECK)
		local waiter: FlushWaiter = { thread = platform.running(), done = false, timer = nil }
		table.insert(flushWaiters, waiter)
		if wakeAt < math.huge then
			waiter.timer = platform.delay(math.max(0, wakeAt - now), function()
				waiter.timer = nil
				if not waiter.done then
					waiter.done = true
					local index = table.find(flushWaiters, waiter)
					if index then
						table.remove(flushWaiters, index)
					end
					platform.resume(waiter.thread)
				end
			end)
		end
		platform.yield()
		waited = true
	end
end

function Shutdown.close(drainTimeout: number): boolean
	local platform = Platform.get()
	closing = true
	closeAt = math.min(closeAt, platform.clock() + drainTimeout)
	wakeSleepers(nil)
	RateLimiter.capWaits(math.max(0, closeAt - platform.clock()))
	return Shutdown.flush(math.max(0, closeAt - platform.clock()))
end

function Shutdown.install(bindToClose: boolean, getDrainTimeout: () -> number)
	if installed or not bindToClose then
		return
	end
	local platform = Platform.get()
	if not platform.isServer() then
		return
	end
	installed = true
	platform.bindToClose(function()
		Shutdown.close(getDrainTimeout())
	end)
end

return Shutdown
