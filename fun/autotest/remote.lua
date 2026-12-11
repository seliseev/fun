--- Связь сценариев тестового режима с экранами
--- Экран (gui_script) создает виджет fun.autotest.remote_widget и регистрируется здесь по id экрана monarch.
--- Сценарий шлет экрану запрос (нажатие, свайп, чтение ноды), виджет выполняет его в контексте gui_script
--- и кладет ответ в M.results. Сценарии пользуются этим через fun.autotest.ui

local druid_helper = require("druid.helper")

---@class fun.autotest.remote.request
---@field id integer
---@field action string "tap" | "swipe" | "back" | "inspect" | "query"
---@field node string|nil Id ноды (tap, inspect)
---@field position vector3|nil Точка на экране (tap)
---@field points vector3[]|nil Точки на экране (swipe)
---@field is_drag boolean|nil Перетаскивание druid drag/scroll (swipe): на телефоне - мультитач
---@field name string|nil Имя запроса экрана (query)

---@class fun.autotest.remote.result
---@field ok boolean
---@field error string|nil
---@field value any

---@class fun.autotest.remote
local M = {}

M.MESSAGE = hash("autotest_remote")

--- Включен ли тестовый режим
M.is_enabled = sys.get_config_int("autotest.enabled", 0) == 1

---@type table<hash, url> Зарегистрированные экраны: id экрана monarch -> url gui_script
M.screens = {}

---@type table<integer, fun.autotest.remote.result> Ответы экранов по id запроса
M.results = {}

local last_request_id = 0

---@param screen_id hash
---@param url url
function M.register(screen_id, url)
	M.screens[screen_id] = url
end

---@param screen_id hash
---@param url url
function M.unregister(screen_id, url)
	if M.screens[screen_id] == url then
		M.screens[screen_id] = nil
	end
end

--- Отправить запрос экрану
---@param screen_id hash
---@param request table Поля fun.autotest.remote.request без id
---@return integer request_id
function M.send(screen_id, request)
	local url = M.screens[screen_id]
	assert(url, "screen is not registered for autotest: " .. tostring(screen_id))
	last_request_id = last_request_id + 1
	request.id = last_request_id
	msg.post(url, M.MESSAGE, request)
	return last_request_id
end

--- Точки в сценариях - в координатах ввода (action.x / action.y: размер экрана из game.project).
--- gui.get_screen_position возвращает пиксели окна, которые на Retina и при другом размере окна отличаются

--- Пиксели окна -> координаты ввода. Вызывать только из gui_script (контекст GUI)
---@param position vector3
---@return vector3
function M.screen_to_action(position)
	local width, height = window.get_size()
	return vmath.vector3(position.x * gui.get_width() / width, position.y * gui.get_height() / height, 0)
end

--- Координаты ввода -> пиксели окна (action.screen_x / action.screen_y)
---@param position vector3
---@return vector3
function M.action_to_screen(position)
	local width, height = window.get_size()
	return vmath.vector3(position.x * width / gui.get_width(), position.y * height / gui.get_height(), 0)
end

--- Размер ноды с учетом масштаба родителей (в координатах ввода). Вызывать только из gui_script.
--- Окно не того размера, что в game.project: нода (adjust mode FIT) рисуется с масштабом fit пикселей на единицу,
--- а координаты ввода растянуты по осям по-разному - пересчитываем так же, как позицию (screen_to_local)
---@param node node
---@return vector3
function M.get_node_size(node)
	local width, height = window.get_size()
	local fit = math.min(width / gui.get_width(), height / gui.get_height())
	local size = vmath.mul_per_elem(gui.get_size(node), druid_helper.get_scene_scale(node, true))
	return vmath.vector3(size.x * fit * gui.get_width() / width, size.y * fit * gui.get_height() / height, 0)
end

--- Центр ноды в координатах ввода. Вызывать только из gui_script (контекст GUI)
---@param node node
---@return vector3
function M.get_node_center(node)
	local position = M.screen_to_action(gui.get_screen_position(node))
	local size = M.get_node_size(node)
	local offset = druid_helper.get_pivot_offset(gui.get_pivot(node))
	return vmath.vector3(position.x - offset.x * size.x, position.y - offset.y * size.y, 0)
end

return M
