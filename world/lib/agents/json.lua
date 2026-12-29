-- Small JSON codec for the agent bridge. Tables built with Json.array encode as
-- lists even when empty; any other table with [1] set does too.

Json = {}

local arrayMeta = { __isArray = true }

function Json.array(list)
	return setmetatable(list or {}, arrayMeta)
end

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

-- The server speaks Latin-1; JSON is UTF-8.
local function escapeByte(char)
	local known = ESCAPES[char]
	if known then
		return known
	end
	local byte = char:byte()
	if byte < 32 or byte == 127 then
		return string.format("\\u%04x", byte)
	end
	return string.char(0xC0 + math.floor(byte / 64), 0x80 + byte % 64)
end

local function quote(text)
	return '"' .. text:gsub('[%c"\\\127-\255]', escapeByte) .. '"'
end

local function write(value, out)
	local kind = type(value)
	if kind == "table" then
		if getmetatable(value) == arrayMeta or value[1] ~= nil then
			out[#out + 1] = "["
			for i = 1, #value do
				if i > 1 then
					out[#out + 1] = ","
				end
				write(value[i], out)
			end
			out[#out + 1] = "]"
		else
			out[#out + 1] = "{"
			local first = true
			for key, item in pairs(value) do
				if not first then
					out[#out + 1] = ","
				end
				first = false
				out[#out + 1] = quote(tostring(key))
				out[#out + 1] = ":"
				write(item, out)
			end
			out[#out + 1] = "}"
		end
	elseif kind == "string" then
		out[#out + 1] = quote(value)
	elseif kind == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			out[#out + 1] = "null"
		elseif value % 1 == 0 then
			out[#out + 1] = string.format("%.0f", value)
		else
			out[#out + 1] = string.format("%.6g", value)
		end
	elseif kind == "boolean" then
		out[#out + 1] = value and "true" or "false"
	else
		out[#out + 1] = "null"
	end
end

function Json.encode(value)
	local out = {}
	write(value, out)
	return table.concat(out)
end

local UNESCAPES = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }

-- Code points outside Latin-1 have no representation in the game.
local function toLatin1(code)
	return code < 256 and string.char(code) or "?"
end

local readValue

local function skip(text, at)
	return text:find("[^ \t\r\n]", at) or #text + 1
end

local function readString(text, at)
	local parts = {}
	local from = at + 1
	while true do
		local stop = text:find('["\\\128-\255]', from)
		if not stop then
			error("unterminated string")
		end
		parts[#parts + 1] = text:sub(from, stop - 1)
		local char = text:sub(stop, stop)
		if char == '"' then
			return table.concat(parts), stop + 1
		elseif char == "\\" then
			local code = text:sub(stop + 1, stop + 1)
			if code == "u" then
				parts[#parts + 1] = toLatin1(tonumber(text:sub(stop + 2, stop + 5), 16) or 63)
				from = stop + 6
			else
				parts[#parts + 1] = UNESCAPES[code] or code
				from = stop + 2
			end
		else
			local lead = char:byte()
			local length = lead >= 0xF0 and 4 or lead >= 0xE0 and 3 or 2
			parts[#parts + 1] = length == 2 and toLatin1((lead - 0xC0) * 64 + (text:byte(stop + 1) or 0x80) - 0x80) or "?"
			from = stop + length
		end
	end
end

local function readObject(text, at)
	local result = {}
	at = skip(text, at + 1)
	if text:sub(at, at) == "}" then
		return result, at + 1
	end
	while true do
		local key
		key, at = readString(text, skip(text, at))
		at = skip(text, at)
		if text:sub(at, at) ~= ":" then
			error("expected ':' at " .. at)
		end
		result[key], at = readValue(text, at + 1)
		at = skip(text, at)
		local char = text:sub(at, at)
		if char == "}" then
			return result, at + 1
		elseif char ~= "," then
			error("expected ',' or '}' at " .. at)
		end
		at = at + 1
	end
end

local function readArray(text, at)
	local result = Json.array()
	at = skip(text, at + 1)
	if text:sub(at, at) == "]" then
		return result, at + 1
	end
	while true do
		result[#result + 1], at = readValue(text, at)
		at = skip(text, at)
		local char = text:sub(at, at)
		if char == "]" then
			return result, at + 1
		elseif char ~= "," then
			error("expected ',' or ']' at " .. at)
		end
		at = at + 1
	end
end

function readValue(text, at)
	at = skip(text, at)
	local char = text:sub(at, at)
	if char == "{" then
		return readObject(text, at)
	elseif char == "[" then
		return readArray(text, at)
	elseif char == '"' then
		return readString(text, at)
	elseif text:sub(at, at + 3) == "true" then
		return true, at + 4
	elseif text:sub(at, at + 4) == "false" then
		return false, at + 5
	elseif text:sub(at, at + 3) == "null" then
		return nil, at + 4
	end
	local number = text:match("^-?%d+%.?%d*[eE]?[+-]?%d*", at)
	if not number then
		error("unexpected character at " .. at)
	end
	return tonumber(number), at + #number
end

-- Returns the decoded value, or nil and the error.
function Json.decode(text)
	local ok, value = pcall(readValue, text, 1)
	if ok then
		return value
	end
	return nil, value
end
