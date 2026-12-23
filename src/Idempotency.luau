--!strict

local Platform = require("./Platform")

local Idempotency = {}

Idempotency.MAX_USER_LENGTH = 56
Idempotency.MAX_GENERATION = 5
Idempotency.MAX_CHUNKS = 100

function Idempotency.generate(): string
	return Platform.get().guid()
end

function Idempotency.validate(key: any): string?
	if type(key) ~= "string" then
		return `idempotencyKey must be a string (or false for none), got {typeof(key)}`
	end
	if #key < 1 or #key > Idempotency.MAX_USER_LENGTH then
		return `idempotencyKey must be 1 to {Idempotency.MAX_USER_LENGTH} characters`
	end
	if not string.match(key, "^[%w_%.:%-]+$") then
		return "idempotencyKey may contain only letters, digits and . _ : -"
	end
	if string.match(key, "%.[rc]%d+$") then
		return "idempotencyKey may not end in .r<digits> or .c<digits> (reserved for derived keys)"
	end
	return nil
end

function Idempotency.generation(base: string, generation: number): string
	if generation <= 0 then
		return base
	end
	return `{base}.r{generation}`
end

function Idempotency.chunk(base: string, index: number): string
	return `{base}.c{index}`
end

return Idempotency
