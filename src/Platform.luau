--!strict

local Types = require("./Types")

type Platform = Types.Platform

local Platform = {}

local current: Platform? = nil

local function robloxPlatform(): Platform
	local HttpService = game:GetService("HttpService")
	local RunService = game:GetService("RunService")
	local rng = Random.new()

	local platform: Platform = {
		request = function(req)
			return (HttpService:RequestAsync(req :: any) :: any) :: Types.HttpResponse
		end,
		jsonEncode = function(value)
			return HttpService:JSONEncode(value)
		end,
		jsonDecode = function(text)
			return HttpService:JSONDecode(text)
		end,
		getSecret = function(name)
			return HttpService:GetSecret(name)
		end,
		isSecret = function(value)
			return typeof(value) == "Secret"
		end,
		withBearer = function(credential)
			if typeof(credential) == "Secret" then
				return (credential :: any):AddPrefix("Bearer ")
			end
			return "Bearer " .. tostring(credential)
		end,
		guid = function()
			return HttpService:GenerateGUID(false)
		end,
		urlEncode = function(text)
			return HttpService:UrlEncode(text)
		end,
		isoDate = function(unixSeconds)
			return DateTime.fromUnixTimestamp(math.floor(unixSeconds)):ToIsoDate()
		end,
		dateTimeToIso = function(value)
			if typeof(value) == "DateTime" then
				return (value :: DateTime):ToIsoDate()
			end
			return nil
		end,
		userIdOf = function(value)
			if typeof(value) == "Instance" and (value :: Instance):IsA("Player") then
				return (value :: Player).UserId
			end
			return nil
		end,
		isServer = function()
			return RunService:IsServer()
		end,
		bindToClose = function(callback)
			game:BindToClose(callback)
		end,
		clock = os.clock,
		now = function()
			return DateTime.now().UnixTimestampMillis / 1000
		end,
		random = function()
			return rng:NextNumber()
		end,
		wait = function(seconds)
			task.wait(seconds)
		end,
		spawn = function(fn, ...)
			return task.spawn(fn, ...)
		end,
		defer = function(fn, ...)
			return task.defer(fn, ...)
		end,
		delay = function(seconds, fn, ...)
			return task.delay(seconds, fn, ...)
		end,
		cancel = function(thread)
			pcall(task.cancel, thread)
		end,
		running = function()
			return coroutine.running()
		end,
		yield = function()
			return coroutine.yield()
		end,
		resume = function(thread, ...)
			if coroutine.status(thread) == "suspended" then
				task.spawn(thread, ...)
			end
		end,
		deferResume = function(thread, ...)
			if coroutine.status(thread) ~= "dead" then
				task.defer(thread, ...)
			end
		end,
		print = function(message)
			print(message)
		end,
		warn = function(message)
			warn(message)
		end,
	}
	return platform
end

function Platform.get(): Platform
	local platform = current
	if platform == nil then
		platform = robloxPlatform()
		current = platform
	end
	return platform :: Platform
end

return Platform
