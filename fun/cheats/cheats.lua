--- FUN Cheats: общая чит-панель.
--- Игра регистрирует вкладки и пункты, панель fun/cheats/cheats.gui рисует их при первом открытии.
--- Вкладка general со сбросом прогресса есть всегда.
---
--- local cheats = require("fun.cheats.cheats")
--- cheats.button("general", function() return "GOD MODE: " .. (god and "ON" or "OFF") end, function() god = not god end)
--- cheats.token("player", "Money", "money")
--- cheats.value("player", "Level", get_level, set_level)
--- cheats.events("liveops", { { title, status(), to_reward(left), get_type(), next_type() } })
--- cheats.select("garden", "Plant", get_plant_names, function(index) go_plant(index) end, get_plant_index)

local saver = require("saver.saver")
local wallet = require("fun.modules.wallet")
local game = require("fun.modules.game")

local M = {
	--- false - нет кнопки CHEATS и FPS (например, в тестовом режиме)
	enabled = true,
	--- Ключи сохранения, которые переживают сброс прогресса
	keep_keys = { "saver", "fun.device" },
	--- Кнопка CHEATS: сдвиг от левого верхнего угла безопасной зоны
	open_offset = vmath.vector3(4, -64, 0),
	--- FPS и память: у левого края, верх - на stats_y от верха безопасной зоны; плашку можно перетащить
	stats_y = -4,
	--- Показывать FPS и память и в release-движке (по умолчанию - только в debug)
	stats_release = false,
	---@type table[] { id, title, items }
	tabs = {},
}

---@param id string
---@param title string|nil
---@return table
function M.tab(id, title)
	for _, tab in ipairs(M.tabs) do
		if tab.id == id then
			tab.title = title or tab.title
			return tab
		end
	end
	local tab = { id = id, title = title or (id:sub(1, 1):upper() .. id:sub(2)), items = {} }
	table.insert(M.tabs, tab)
	return tab
end

---@param tab_id string
---@param text string|fun():string Подпись; функцию панель зовет каждый кадр
---@param on_click fun()
function M.button(tab_id, text, on_click)
	table.insert(M.tab(tab_id).items, { type = "button", text = text, on_click = on_click })
end

--- Число с кнопками ±1…1000 и полем ввода
---@param tab_id string
---@param title string
---@param get fun():number
---@param set fun(value:number)
function M.value(tab_id, title, get, set)
	table.insert(M.tab(tab_id).items, { type = "value", title = title, get = get, set = set })
end

---@param tab_id string
---@param title string
---@param token_id string Токен кошелька FUN
function M.token(tab_id, title, token_id)
	M.value(tab_id, title, function() return wallet.get(token_id) end, function(value)
		wallet.set(token_id, value, "cheat", "cheats")
		wallet.sync_visual(token_id)
	end)
end

--- Выбор события и кнопки GET NEXT REWARD, NEXT REWARD - 1, TYPE.
--- Событие: title, status() - строка состояния, to_reward(left) - чтобы до награды этапа осталось left,
--- get_type() / next_type() - тип события и смена на следующий
---@param tab_id string
---@param events table[]
function M.events(tab_id, events)
	table.insert(M.tab(tab_id).items, { type = "events", events = events })
end

--- Выпадающий список с кнопкой GO справа: тап по полю открывает список (с прокруткой), выбор закрывает его,
--- GO применяет выбранный пункт
---@param tab_id string
---@param title string
---@param options string[]|fun():string[] Пункты; функцию панель зовет при каждом открытии списка
---@param on_confirm fun(index:integer, option:string)
---@param get_index (fun():integer)|nil Пункт, выбранный при открытии панели (например, текущий)
function M.select(tab_id, title, options, on_confirm, get_index)
	table.insert(M.tab(tab_id).items, {
		type = "select", title = title, options = options, on_confirm = on_confirm, get_index = get_index,
	})
end

--- Стирает сохранение, кроме keep_keys, и перезапускает игру
function M.reset_progress()
	local state = saver.get_game_state()
	local keep = {}
	for _, key in ipairs(M.keep_keys) do
		keep[key] = state[key]
	end
	-- Модули держат ссылки на старые таблицы, но до перезапуска сохраняется уже только новое состояние
	saver.set_game_state(keep)
	saver.save_game_state()
	game.reboot()
end

table.insert(M.tab("general").items, { type = "reset" })

return M
