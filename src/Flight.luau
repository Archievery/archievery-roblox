--!strict

local Platform = require("./Platform")
local Shutdown = require("./Shutdown")

local Flight = {}

local CHECK_EVERY = 5

type Waiter = { thread: thread, done: boolean, timer: thread? }

export type Flight = {
	leader: thread,
	expires: number,
	done: boolean,
	ok: boolean,
	value: any,
	waiters: { Waiter },
}

function Flight.start(leaseUntil: number): Flight
	return {
		leader = Platform.get().running(),
		expires = leaseUntil,
		done = false,
		ok = false,
		value = nil,
		waiters = {},
	}
end

function Flight.isStale(flight: Flight): boolean
	if flight.done then
		return false
	end
	return coroutine.status(flight.leader) == "dead" or Platform.get().clock() >= flight.expires
end

local function waitFor(flight: Flight, giveUpAt: number): "done" | "stale" | "timeout"
	local platform = Platform.get()
	while true do
		if flight.done then
			return "done"
		end
		if Flight.isStale(flight) then
			return "stale"
		end
		local now = platform.clock()
		if now >= giveUpAt then
			return "timeout"
		end
		local waiter: Waiter = { thread = platform.running(), done = false, timer = nil }
		table.insert(flight.waiters, waiter)
		local at = math.min(giveUpAt, flight.expires, now + CHECK_EVERY)
		waiter.timer = platform.delay(math.max(0, at - now), function()
			waiter.timer = nil
			if not waiter.done then
				waiter.done = true
				local index = table.find(flight.waiters, waiter)
				if index then
					table.remove(flight.waiters, index)
				end
				platform.resume(waiter.thread)
			end
		end)
		platform.yield()
	end
end

function Flight.wait(flight: Flight, giveUpAt: number): "done" | "stale" | "timeout"
	if flight.done then
		return "done"
	end
	local token = Shutdown.enter(math.min(giveUpAt, flight.expires) + CHECK_EVERY + 1)
	local ok, outcome = pcall(waitFor, flight, giveUpAt)
	Shutdown.leave(token)
	if not ok then
		error(outcome, 0)
	end
	return outcome
end

function Flight.finish(flight: Flight, ok: boolean, value: any)
	if flight.done then
		return
	end
	flight.done = true
	flight.ok = ok
	flight.value = value
	local platform = Platform.get()
	local waiters = flight.waiters
	flight.waiters = {}
	for _, waiter in waiters do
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

return Flight
