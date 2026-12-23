--!strict

local Types = require("./Types")

type ApiError = Types.ApiError
type Result<T> = Types.Result<T>

local Result = {}

local ErrorMeta = {}
ErrorMeta.__tostring = function(err: ApiError): string
	if err.status and err.status > 0 then
		return `{err.code} ({err.status}): {err.message}`
	end
	return `{err.code}: {err.message}`
end

function Result.error(fields: { [string]: any }): ApiError
	local err = table.clone(fields)
	if err.status == nil then
		err.status = 0
	end
	return setmetatable(err, ErrorMeta) :: any
end

function Result.localError(code: string, message: string, extra: { [string]: any }?): ApiError
	local fields: { [string]: any } = { code = code, message = message, status = 0 }
	if extra then
		for k, v in extra do
			fields[k] = v
		end
	end
	return Result.error(fields)
end

export type Meta = { [string]: any }
function Result.ok<T>(data: T, meta: Meta?): Result<T>
	local m: any = meta or {}
	return {
		success = true,
		data = data,
		error = nil,
		status = m.status or 200,
		attempts = m.attempts or 0,
		replayed = m.replayed == true,
		idempotencyKey = m.idempotencyKey,
	}
end

function Result.fail<T>(err: ApiError, meta: Meta?): Result<T>
	local m: any = meta or {}
	return {
		success = false,
		data = nil,
		error = err,
		status = m.status or err.status or 0,
		attempts = m.attempts or 0,
		replayed = m.replayed == true,
		idempotencyKey = m.idempotencyKey,
	}
end

function Result.invalid<T>(message: string, idempotencyKey: string?): Result<T>
	return Result.fail(Result.localError("INVALID_ARGUMENT", message), { idempotencyKey = idempotencyKey })
end

return Result
