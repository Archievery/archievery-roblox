--!strict

local Client = require("./Client")
local Credential = require("./Credential")
local Platform = require("./Platform")
local Settings = require("./Settings")
local Shutdown = require("./Shutdown")

local Keys = {}

local registry: { [string]: any } = {}

type NameWaiter = { thread: thread, done: boolean, timer: thread? }
local nameWaiters: { [string]: { NameWaiter } } = {}

local CREATE_FIELDS = { secret = true, key = true, name = true, clanId = true }

local function fail(message: string): never
	error("Archievery: " .. message, 4)
end

local function wakeWaiters(name: string, client: any)
	local waiting = nameWaiters[name]
	if waiting == nil then
		return
	end
	nameWaiters[name] = nil
	local platform = Platform.get()
	for _, waiter in waiting do
		if not waiter.done then
			waiter.done = true
			if waiter.timer then
				platform.cancel(waiter.timer)
				waiter.timer = nil
			end
			platform.deferResume(waiter.thread, client)
		end
	end
end

local function sameSource(a: { kind: string, value: any }, b: { kind: string, value: any }): boolean
	return a.kind == b.kind and rawequal(a.value, b.value)
end

local function sameValue(a: any, b: any): boolean
	if type(a) ~= "table" or type(b) ~= "table" then
		return a == b
	end
	for k, v in a do
		if not sameValue(v, b[k]) then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

local secretBudgets: { [any]: string } = setmetatable({}, { __mode = "k" }) :: any
local nextSecretBudget = 0

local function digest(text: string): string
	local hash = 2166136261
	for index = 1, #text do
		hash = bit32.bxor(hash, string.byte(text, index))
		hash = (bit32.lshift(hash, 24) + hash * 403) % 4294967296
	end
	return string.format("%08x", hash)
end

local function budgetFor(source: { kind: string, value: any }): string
	if source.kind == "secret" then
		return "secret:" .. source.value
	end
	if type(source.value) == "string" then
		return "raw:" .. digest(source.value)
	end
	local id = secretBudgets[source.value]
	if id == nil then
		nextSecretBudget += 1
		id = `rawsecret:{nextSecretBudget}`
		secretBudgets[source.value] = id
	end
	return id :: string
end

function Keys.create(options: any): any
	local platform = Platform.get()
	if not platform.isServer() then
		fail("createKey only works on the server (a Script, not a LocalScript). Never send an API key to players.")
	end

	if type(options) == "string" then
		if Credential.looksLikeKey(options) then
			-- Deliberately does not repeat the value: error messages end up in logs.
			fail(
				'createKey("arc_…") looks like a raw API key, not a secret name. Pass raw keys as { key = … }, or better, store the key in the Secrets Store and pass the secret\'s name.'
			)
		end
		options = { secret = options }
	elseif type(options) ~= "table" then
		fail(`createKey expects a secret name or an options table, got {typeof(options)}`)
	end

	for field in options do
		if
			type(field) ~= "string"
			or not (CREATE_FIELDS[field] or Settings.isKeyScoped(field) or Settings.isGlobalOnly(field))
		then
			fail(`unknown createKey option {tostring(field)}`)
		end
	end

	local secretName = options.secret
	local rawKey = options.key
	if (secretName == nil) == (rawKey == nil) then
		fail("createKey needs exactly one of secret (a Secrets Store name) or key")
	end

	local source: { kind: string, value: any }
	if secretName ~= nil then
		if type(secretName) ~= "string" or secretName == "" or #secretName > 100 then
			fail("secret must be the name of a secret in the Secrets Store")
		end
		if Credential.looksLikeKey(secretName) then
			fail("secret must be the secret's name, not the key itself. Pass raw keys as { key = … }.")
		end
		source = { kind = "secret", value = secretName }
	else
		if type(rawKey) == "string" then
			if not Credential.isWellFormedKey(rawKey) then
				fail(
					"key is not an Archievery v3 API key (arc_ followed by 43 characters). Keys from Archievery v2 must be regenerated in the dashboard."
				)
			end
		elseif not platform.isSecret(rawKey) then
			fail(`key must be a string or a Secret from HttpService:GetSecret(), got {typeof(rawKey)}`)
		end
		source = { kind = "raw", value = rawKey }
	end

	local name = options.name
	if name == nil then
		name = if secretName ~= nil then secretName else "default"
	end
	if type(name) ~= "string" or #name < 1 or #name > 50 then
		fail("name must be a string of 1 to 50 characters")
	end
	if Credential.looksLikeKey(name) then
		fail("name looks like an API key; never use a key as a name")
	end

	local clanId = options.clanId
	if clanId ~= nil and (type(clanId) ~= "string" or clanId == "" or string.find(clanId, "[%s/?#]")) then
		fail("clanId must be the clan's id")
	end

	local overrides = Settings.keyOverrides(options)

	local existing = registry[name]
	if existing then
		if not sameSource(existing._source, source) then
			fail(`a key named "{name}" already exists with a different source. Remove it first or choose another name.`)
		end
		if existing._givenClanId ~= clanId or not sameValue(existing._overrides, overrides) then
			fail(
				`a key named "{name}" already exists with different options. Give every createKey of one name the same options, or use another name.`
			)
		end
		return existing
	end

	local credential = if secretName ~= nil then Credential.fromSecret(secretName) else Credential.fromRaw(rawKey)
	local client = Client.new(name, credential, overrides, clanId, source, budgetFor(source), Keys)
	registry[name] = client

	local global = Settings.global()
	Shutdown.install(global.shutdown.bindToClose, function()
		return Settings.global().shutdown.drainTimeout
	end)

	wakeWaiters(name, client)
	return client
end

function Keys.get(name: string): any?
	return registry[name]
end

function Keys.wait(name: string, timeout: number?): any?
	local existing = registry[name]
	if existing then
		return existing
	end
	local seconds = if timeout == nil then 30 else timeout
	if seconds <= 0 then
		return nil
	end
	local platform = Platform.get()
	local waiter: NameWaiter = { thread = platform.running(), done = false, timer = nil }
	local list = nameWaiters[name]
	if list == nil then
		list = {}
		nameWaiters[name] = list
	end
	table.insert(list :: { NameWaiter }, waiter)
	waiter.timer = platform.delay(seconds, function()
		waiter.timer = nil
		if not waiter.done then
			waiter.done = true
			local current = nameWaiters[name]
			if current then
				local index = table.find(current, waiter)
				if index then
					table.remove(current, index)
				end
			end
			platform.resume(waiter.thread, nil)
		end
	end)
	return platform.yield()
end

function Keys.removeClient(client: any): boolean
	if registry[client.name] == client then
		registry[client.name] = nil
	end
	local wasLive = not client._removed
	Client._destroy(client)
	return wasLive
end

function Keys.remove(name: string): boolean
	local client = registry[name]
	if client == nil then
		return false
	end
	return Keys.removeClient(client)
end

function Keys.list(): { string }
	local names = {}
	for name in registry do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

function Keys.clearKeyInfo()
	for _, client in registry do
		client:clearKeyInfo()
	end
end

function Keys.removeAll()
	local clients = {}
	for _, client in registry do
		table.insert(clients, client)
	end
	table.clear(registry)
	for _, client in clients do
		Client._destroy(client)
	end
end

return Keys
