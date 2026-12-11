--- Запись вызовов аналитики в сценариях: подменяет публичные функции fun.modules.analytics (контроллер аналитики
--- вызывает их через таблицу модуля), вызовы по-прежнему уходят в провайдеры. Обязательно вызвать stop() в конце сценария

local analytics = require("fun.modules.analytics.analytics")

--- Функции аналитики, которые записываем
local METHODS = {
	"purchase",
	"ad_rw_show", "ad_rw_reward_received", "ad_rw_failed_show",
	"ad_inter_show", "ad_inter_failed_show",
	"ad_banner_show", "ad_banner_failed_show",
	"resource_added", "resource_spent",
	"progression_start", "progression_complete", "progression_fail",
	"set_user_property",
	"design_event",
}

---@class fun.autotest.analytics_spy.call
---@field method string Функция аналитики
---@field args table Аргументы вызова (args.n - их число)

---@class fun.autotest.analytics_spy.event
---@field name string
---@field params table
---@field parts table
---@field value number|nil

---@class fun.autotest.analytics_spy
local M = {}

--- Настоящие функции аналитики: method -> function
local originals = {}
---@type fun.autotest.analytics_spy.call[]
local calls = {}
--- Все resource_added / resource_spent с start(): clear() и take_calls() их не трогают
---@type fun.autotest.analytics_spy.call[]
local resource_calls = {}

--- Начать запись (старые записи сбрасываются)
function M.start()
	calls = {}
	resource_calls = {}
	for _, method in ipairs(METHODS) do
		originals[method] = originals[method] or analytics[method]
		local original = originals[method]
		analytics[method] = function(...)
			local call = { method = method, args = { n = select("#", ...), ... } }
			table.insert(calls, call)
			if method == "resource_added" or method == "resource_spent" then
				table.insert(resource_calls, call)
			end
			return original(...)
		end
	end
end

--- Вернуть настоящие функции аналитики
function M.stop()
	for method, original in pairs(originals) do
		analytics[method] = original
	end
	originals = {}
	calls = {}
	resource_calls = {}
end

--- Все resource-вызовы с start(), включая уже забранные и сброшенные clear()
---@return fun.autotest.analytics_spy.call[]
function M.get_resource_calls()
	return resource_calls
end

--- Забрать записанные вызовы функции method (остальные остаются)
---@param method string
---@param filter (fun(call: fun.autotest.analytics_spy.call): boolean)|nil Забрать только подходящие
---@return fun.autotest.analytics_spy.call[]
function M.take_calls(method, filter)
	local taken = {}
	local rest = {}
	for _, call in ipairs(calls) do
		local is_taken = call.method == method and (not filter or filter(call))
		table.insert(is_taken and taken or rest, call)
	end
	calls = rest
	return taken
end

--- Забрать записанные design-события с именем name (остальные остаются)
---@param name string
---@return fun.autotest.analytics_spy.event[]
function M.take(name)
	local taken = {}
	for _, call in ipairs(M.take_calls("design_event", function(call) return call.args[1] == name end)) do
		local args = call.args
		table.insert(taken, { name = args[1], params = args[2] or {}, parts = args[3] or {}, value = args[4] })
	end
	return taken
end

--- Сбросить все записанные вызовы
function M.clear()
	calls = {}
end

return M
