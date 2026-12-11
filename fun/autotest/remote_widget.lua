--- Druid-виджет экрана для сценариев тестового режима (вне тестового режима ничего не делает)
--- Подключение в gui_script сразу после druid.new:
---   self.druid:new_widget(autotest_remote_widget, nil, nil, <id экрана monarch>[, queries[, input_fn]])
--- Нажатия идут в druid экрана (self.druid:on_input), как настоящий ввод. Если on_input экрана делает
--- что-то кроме druid:on_input, его логику выносят в local-функцию и передают как input_fn.
--- queries - необязательные запросы экрана для сценариев: имя -> функция(self gui_script), возвращает данные

local remote = require("fun.autotest.remote")

local druid_const = require("druid.const")
local druid_helper = require("druid.helper")

local TOUCH = hash("touch")
local KEY_BACK = hash("key_back")

---@class fun.autotest.remote_widget: druid.widget
---@field screen_id hash
---@field url url
---@field input_fn fun(self: table, action_id: hash, action: table)|nil
---@field queries table<string, fun(self: table): any>
local M = {}

---@param position vector3 В координатах ввода
---@param phase string "pressed" | "repeated" | "released"
---@return table
local function touch_action(position, phase)
	local screen = remote.action_to_screen(position)
	return {
		x = position.x,
		y = position.y,
		screen_x = screen.x,
		screen_y = screen.y,
		dx = 0,
		dy = 0,
		screen_dx = 0,
		screen_dy = 0,
		value = 1,
		pressed = phase == "pressed",
		repeated = phase == "repeated",
		released = phase == "released",
	}
end

---@param self fun.autotest.remote_widget
---@param request_id integer
---@param ok boolean
---@param value any Значение или текст ошибки
local function respond(self, request_id, ok, value)
	remote.results[request_id] = ok and { ok = true, value = value } or { ok = false, error = tostring(value) }
end

--- Точка нажатия: заданная или центр ноды (нода должна быть включена и попадать под нажатие)
---@param request fun.autotest.remote.request
---@return vector3
local function get_tap_position(request)
	if request.position then
		return request.position
	end
	local node = gui.get_node(request.node)
	assert(gui.is_enabled(node, true), "node is disabled: " .. request.node)
	local position = remote.get_node_center(node)
	assert(gui.pick_node(node, position.x, position.y), "node is not under its center: " .. request.node)
	return position
end

--- Отправить в gui_script последовательность нажатий по кадру на каждое
---@param self fun.autotest.remote_widget
---@param request_id integer
---@param actions table[] { action_id, action }
---@param index integer
local function play_actions(self, request_id, actions, index)
	local context = self:get_context()
	local ok, err
	if self.input_fn then
		ok, err = pcall(self.input_fn, context, actions[index][1], actions[index][2])
	else
		ok, err = pcall(context.druid.on_input, context.druid, actions[index][1], actions[index][2])
	end
	if not ok then
		respond(self, request_id, false, err)
		return
	end
	if index == #actions then
		respond(self, request_id, true)
		return
	end
	timer.delay(0, false, function()
		play_actions(self, request_id, actions, index + 1)
	end)
end

---@param self fun.autotest.remote_widget
---@param request fun.autotest.remote.request
local function handle(self, request)
	if request.action == "tap" then
		local position = get_tap_position(request)
		play_actions(self, request.id, {
			{ TOUCH, touch_action(position, "pressed") },
			{ TOUCH, touch_action(position, "released") },
		}, 1)
	elseif request.action == "swipe" then
		local actions = { { TOUCH, touch_action(request.points[1], "pressed") } }
		for i = 2, #request.points do
			table.insert(actions, { TOUCH, touch_action(request.points[i], "repeated") })
		end
		table.insert(actions, { TOUCH, touch_action(request.points[#request.points], "released") })
		-- Перетаскивание (druid drag/scroll) на телефоне слушает только мультитач
		if request.is_drag and druid_helper.is_mobile() then
			for _, item in ipairs(actions) do
				local touch = item[2]
				touch.id = 0
				item[1] = druid_const.ACTION_MULTITOUCH
				item[2] = { x = touch.x, y = touch.y, pressed = touch.pressed, released = touch.released, repeated = touch.repeated, touch = { touch } }
			end
		end
		play_actions(self, request.id, actions, 1)
	elseif request.action == "back" then
		play_actions(self, request.id, { { KEY_BACK, { released = true } } }, 1)
	elseif request.action == "inspect" then
		local node = gui.get_node(request.node)
		local has_text, text = pcall(gui.get_text, node)
		respond(self, request.id, true, {
			text = has_text and text or nil,
			is_enabled = gui.is_enabled(node, true),
			is_visible = gui.get_visible(node),
			position = remote.get_node_center(node),
		})
	elseif request.action == "query" then
		local query = self.queries[request.name]
		assert(query, "unknown query: " .. tostring(request.name))
		respond(self, request.id, true, query(self:get_context()))
	else
		error("unknown action: " .. tostring(request.action))
	end
end

---@param screen_id hash Id экрана monarch
---@param queries table<string, fun(self: table): any>|nil
---@param input_fn fun(self: table, action_id: hash, action: table)|nil Обработчик ввода экрана, по умолчанию self.druid:on_input
function M:init(screen_id, queries, input_fn)
	if not remote.is_enabled then
		return
	end
	self.screen_id = screen_id
	self.input_fn = input_fn
	self.queries = queries or {}
	self.url = msg.url()
	remote.register(screen_id, self.url)
end

function M:on_remove()
	if self.url then
		remote.unregister(self.screen_id, self.url)
	end
end

function M:on_message(message_id, message, sender)
	if message_id ~= remote.MESSAGE or not self.url then
		return
	end
	local ok, err = pcall(handle, self, message)
	if not ok then
		respond(self, message.id, false, err)
	end
end

return M
