--- Действия сценариев с экранами: ожидание экранов monarch, нажатия, свайпы, чтение нод
--- Работает через fun.autotest.remote: экран должен создать fun.autotest.remote_widget

local monarch = require("monarch.monarch")

local remote = require("fun.autotest.remote")

---@class fun.autotest.ui
local M = {}

local DEFAULT_TIMEOUT = 5

--- Состояние monarch для сообщений об ошибках
---@return string
function M.describe_monarch()
	local ids = {}
	for _, id in ipairs(monarch.get_stack()) do
		table.insert(ids, tostring(id))
	end
	return "monarch stack [" .. table.concat(ids, ", ") .. "], busy=" .. tostring(monarch.is_busy())
end

--- Ждать условие; при таймауте в ошибке - состояние monarch
---@param t fun.autotest.context
---@param condition fun(): boolean
---@param timeout number
---@param what string
local function wait_for(t, condition, timeout, what)
	local deadline = socket.gettime() + timeout
	while not condition() do
		if socket.gettime() > deadline then
			error(what .. ": timeout; " .. M.describe_monarch(), 3)
		end
		t.wait(0)
	end
end

--- Ждать, пока экран не покажется и не закончит переход
---@param t fun.autotest.context
---@param screen_id hash
---@param timeout number|nil
function M.wait_screen(t, screen_id, timeout)
	wait_for(t, function()
		return monarch.screen_exists(screen_id) and monarch.is_visible(screen_id) and remote.screens[screen_id] ~= nil and not monarch.is_busy()
	end, timeout or DEFAULT_TIMEOUT, "screen visible: " .. tostring(screen_id))
end

--- Ждать, пока экран не закроется
---@param t fun.autotest.context
---@param screen_id hash
---@param timeout number|nil
function M.wait_closed(t, screen_id, timeout)
	wait_for(t, function()
		return not monarch.is_visible(screen_id) and remote.screens[screen_id] == nil and not monarch.is_busy()
	end, timeout or DEFAULT_TIMEOUT, "screen closed: " .. tostring(screen_id))
end

--- Ждать, пока экран не станет верхним (поверх него ничего не открыто)
---@param t fun.autotest.context
---@param screen_id hash
---@param timeout number|nil
function M.wait_top(t, screen_id, timeout)
	wait_for(t, function()
		return monarch.top() == screen_id and remote.screens[screen_id] ~= nil and not monarch.is_busy()
	end, timeout or DEFAULT_TIMEOUT, "screen on top: " .. tostring(screen_id))
end

--- Отправить запрос экрану и дождаться ответа. Если экран закрылся от этого действия, ответа нет - это не ошибка
---@param t fun.autotest.context
---@param screen_id hash
---@param request table
---@return any value
function M.request(t, screen_id, request)
	local url = remote.screens[screen_id]
	local request_id = remote.send(screen_id, request)
	t.wait_until(function()
		return remote.results[request_id] ~= nil or remote.screens[screen_id] ~= url
	end, DEFAULT_TIMEOUT, request.action .. " " .. tostring(request.node or request.name or "") .. " on " .. tostring(screen_id))

	local result = remote.results[request_id]
	remote.results[request_id] = nil
	if result and not result.ok then
		error(request.action .. " on " .. tostring(screen_id) .. ": " .. tostring(result.error), 3)
	end
	return result and result.value
end

--- Нажать на ноду (по id) или в точку экрана
---@param t fun.autotest.context
---@param screen_id hash
---@param target string|vector3 Id ноды или точка на экране
function M.tap(t, screen_id, target)
	if type(target) == "string" then
		M.request(t, screen_id, { action = "tap", node = target })
	else
		M.request(t, screen_id, { action = "tap", position = target })
	end
	-- Кадр на обработку нажатия (monarch.show и т.п.)
	t.wait(0)
end

--- Провести пальцем через точки экрана (нажатие в первой, отпускание в последней)
---@param t fun.autotest.context
---@param screen_id hash
---@param points vector3[]
---@param is_drag boolean|nil Перетаскивание (прокрутка druid): на телефоне druid слушает только мультитач
function M.swipe(t, screen_id, points, is_drag)
	M.request(t, screen_id, { action = "swipe", points = points, is_drag = is_drag })
	t.wait(0)
end

--- Нажать «назад» (Android back / Esc)
---@param t fun.autotest.context
---@param screen_id hash
function M.back(t, screen_id)
	M.request(t, screen_id, { action = "back" })
	t.wait(0)
end

---@class fun.autotest.ui.node_info
---@field text string|nil
---@field is_enabled boolean
---@field is_visible boolean
---@field position vector3

--- Прочитать состояние ноды
---@param t fun.autotest.context
---@param screen_id hash
---@param node_id string
---@return fun.autotest.ui.node_info
function M.inspect(t, screen_id, node_id)
	return M.request(t, screen_id, { action = "inspect", node = node_id })
end

--- Текст ноды
---@param t fun.autotest.context
---@param screen_id hash
---@param node_id string
---@return string|nil
function M.text(t, screen_id, node_id)
	return M.inspect(t, screen_id, node_id).text
end

--- Выполнить запрос экрана (функции queries виджета экрана)
---@param t fun.autotest.context
---@param screen_id hash
---@param name string
---@return any
function M.query(t, screen_id, name)
	return M.request(t, screen_id, { action = "query", name = name })
end

--- Ждать, пока monarch не закончит переходы
---@param t fun.autotest.context
---@param timeout number|nil
function M.wait_idle(t, timeout)
	wait_for(t, function() return not monarch.is_busy() end, timeout or DEFAULT_TIMEOUT, "monarch idle")
end

return M
