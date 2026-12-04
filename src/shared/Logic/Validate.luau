--!strict
-- Pure payload validators for untrusted (client) data. Every function takes
-- `any`, never errors, and returns a boolean. NaN and +/-inf are never valid.

local Validate = {}

function Validate.isFiniteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function Validate.isNumberInRange(v: any, min: number, max: number): boolean
	return Validate.isFiniteNumber(v) and v >= min and v <= max
end

function Validate.isInteger(v: any, min: number, max: number): boolean
	return Validate.isNumberInRange(v, min, max) and v == math.floor(v)
end

-- `maxLen` is in bytes (string.len); the empty string is allowed.
function Validate.isString(v: any, maxLen: number): boolean
	return type(v) == "string" and #v <= maxLen
end

function Validate.isOneOf(v: any, list: { any }): boolean
	return v ~= nil and table.find(list, v) ~= nil
end

-- A direction/aim vector component pair: finite, length <= 1.01 (small slack
-- for float rounding on the client).
function Validate.isUnitVectorish(x: any, y: any): boolean
	if not (Validate.isFiniteNumber(x) and Validate.isFiniteNumber(y)) then
		return false
	end
	return x * x + y * y <= 1.01 * 1.01
end

return Validate
