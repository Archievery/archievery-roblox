--!strict

local Platform = require("./Platform")

local Log = {}

local WARN_ONCE_SECONDS = 60
local lastWarned: { [string]: number } = {}

local function prefix(name: string?): string
	if name then
		return `[Archievery:{name}] `
	end
	return "[Archievery] "
end

function Log.verbose(enabled: boolean, name: string?, message: string)
	if enabled then
		Platform.get().print(prefix(name) .. message)
	end
end

function Log.warn(name: string?, message: string)
	Platform.get().warn(prefix(name) .. message)
end

function Log.warnOnce(name: string?, code: string, message: string)
	local platform = Platform.get()
	local id = (name or "") .. "\0" .. code
	local now = platform.clock()
	local last = lastWarned[id]
	if last ~= nil and now - last < WARN_ONCE_SECONDS then
		return
	end
	lastWarned[id] = now
	platform.warn(prefix(name) .. message)
end

return Log
