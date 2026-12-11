--- Проверки для сценариев тестового режима
--- При провале бросают ошибку, runner помечает сценарий как FAIL

---@class fun.autotest.expect
local M = {}

local function fail(message, default_message)
	-- level 3: место вызова проверки в сценарии
	error(message and (message .. ": " .. default_message) or default_message, 3)
end

--- Значение должно быть истинным
---@param value any
---@param message string|nil
function M.is_true(value, message)
	if not value then
		fail(message, "expected truthy value, got " .. tostring(value))
	end
end

--- Значение должно быть ложным
---@param value any
---@param message string|nil
function M.is_false(value, message)
	if value then
		fail(message, "expected falsy value, got " .. tostring(value))
	end
end

--- Значения должны быть равны (оператор ==)
---@param actual any
---@param expected any
---@param message string|nil
function M.equal(actual, expected, message)
	if actual ~= expected then
		fail(message, "expected " .. tostring(expected) .. ", got " .. tostring(actual))
	end
end

--- Значение не должно быть nil
---@param value any
---@param message string|nil
function M.not_nil(value, message)
	if value == nil then
		fail(message, "expected not nil")
	end
end

return M
