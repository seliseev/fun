--- FUN Module: lucky_wheel
--- Ежедневное колесо удачи (README «Lucky wheel»): каждый день 1 бесплатная прокрутка и extra_spins_per_day
--- дополнительных - за rewarded-видео или (конфиг когорты с extra_spin = "iap") за покупку. Первая прокрутка -
--- по бесплатному набору, после нее колесо улучшается до дополнительного набора; на нем выпавший сектор переходит
--- в следующий столбец своих values. В локальную полночь всё сбрасывается. Джекпот - не чаще раза в
--- jackpot_cooldown_hours (конфиг; 0 - без ограничения). Результат выбирается и начисляется до анимации: закрытие игры посреди вращения ничего не теряет.
--- Купленная прокрутка - токен spin_token: тратится только нажатием «Крутить» и всегда играет по платному набору
--- (даже если игрок уже выпал из когорты платящих).
--- Модуль хранит состояние и крутит; окно колеса (в игре) только показывает результат. Когда колесо открыто
--- игроку, решает игра: M.set_unlock_condition (по умолчанию - сразу, если включено в конфиге).
---
--- gamedata, раздел lucky_wheel:
---   placement   - плейсмент rewarded-видео (по умолчанию "lucky_wheel")
---   sku         - лот покупки прокрутки, выдает spin_token (по умолчанию "lucky_wheel_spin")
---   spin_token  - токен купленной прокрутки (по умолчанию "wheel_spin")
---   iap_config  - id конфига в wheel.configs с платным набором (по умолчанию "iap")
---   wheel       - конфиг по когортам (segmentation): fun.lucky_wheel.config

local log = require("fun.libs.log")
local event = require("event.event")
local events = require("event.events")
local timex = require("fun.libs.timex")
local tablex = require("fun.libs.tablex")

local const = require("fun.const")
local saver = require("fun.modules.saver")
local wallet = require("fun.modules.wallet")
local gamedata = require("fun.modules.gamedata")
local adsservice = require("fun.modules.adsservice")
local iapservice = require("fun.modules.iapservice")
local segmentation = require("fun.modules.segmentation")
local fun_yagames = require("fun.modules.yagames")

local logger = log.get_logger("fun.lucky_wheel")

local MODULE_NAME = "lucky_wheel"
local SAVE_KEY = "fun.lucky_wheel"
--- Причина начисления наград в кошельке (аналитика resource_added): категория, id - тип прокрутки.
--- Она же - placement покупки прокрутки (аналитика purchase)
local REASON_CATEGORY = "lucky_wheel"
--- Как часто проверять смену суток (секунды)
local UPDATE_INTERVAL = 1

--- Идентификаторы из gamedata (раздел lucky_wheel), по умолчанию
local DEFAULT_IDS = {
	--- Плейсмент rewarded-видео
	placement = "lucky_wheel",
	--- Купленная прокрутка: лот выдает токен, прокрутка его тратит (покупка, отложенная и восстановленная - одним путем)
	sku = "lucky_wheel_spin",
	spin_token = "wheel_spin",
	--- Конфиг с платным набором (wheel.configs): по нему играет любой купленный токен
	iap_config = "iap",
}

---@class fun.lucky_wheel.sector_config
---@field token string Токен награды
---@field weight number Вес выпадения в своем наборе
---@field value integer|nil Награда (бесплатный набор)
---@field values integer[]|nil Награда по столбцам роста (дополнительный набор)
---@field jackpot boolean|nil Сектор джекпота (узкий, сумма скрыта, не чаще раза в jackpot_cooldown_hours)

---@class fun.lucky_wheel.config
---@field is_enabled boolean
---@field unlock_after_level integer|nil Порог открытия для условия игры (M.set_unlock_condition); сам модуль его не проверяет
---@field extra_spins_per_day integer Дополнительных прокруток в день
---@field extra_spin string Тип дополнительной прокрутки: M.SPIN.REWARDED / M.SPIN.IAP
---@field jackpot_cooldown_hours number Джекпот не чаще раза в столько часов (0 - без ограничения)
---@field free_sectors fun.lucky_wheel.sector_config[] Бесплатный набор (общий)
---@field extra_sectors fun.lucky_wheel.sector_config[] Дополнительный набор когорты

---@class fun.lucky_wheel.sector
---@field token string
---@field amount integer
---@field is_jackpot boolean

---@class fun.lucky_wheel.result
---@field sector integer Индекс сектора
---@field token string
---@field amount integer
---@field is_jackpot boolean
---@field spin_type string M.SPIN
---@field spin_number integer Номер прокрутки за день (1..)

---@class fun.lucky_wheel.state
---@field day integer Сутки прокруток (YYYYMMDD, локальная дата)
---@field spins_used integer Прокруток за сутки
---@field sector_levels integer[] Столбец роста каждого сектора дополнительного набора
---@field jackpot_time number Когда последний раз выпал джекпот (секунды, timex.get_time; 0 - не выпадал)
---@field autoshow_day integer Сутки последнего автопоказа

---@class fun.lucky_wheel
local M = {}

--- Тип прокрутки
M.SPIN = {
	FREE = "free",
	REWARDED = "rewarded",
	IAP = "iap",
}

--- Почему крутить нельзя (M.get_spin_status)
M.STATUS = {
	READY = "ready",
	DONE = "done",
	NO_AD = "no_ad",
	NO_PRICE = "no_price",
	LOCKED = "locked",
}

--- Состояние изменилось (сутки, когорта, прокрутка, токен покупки, сохранение из облака) - перерисовать UI
M.on_changed = event.create()
--- Прокрутка выполнена, награда уже в кошельке (визуально позже, если окно открыто): result
M.on_spin = event.create()
--- Окно колеса открылось (аналитика): source ("auto", "button")
M.on_opened = event.create()
--- Окно закрыто (аналитика): spins - прокруток за это открытие
M.on_closed = event.create()
--- Крутить нельзя - нет рекламы или цены (аналитика): reason (M.STATUS)
M.on_unavailable = event.create()

---@type fun.lucky_wheel.state
M.state = {
	day = 0,
	spins_used = 0,
	sector_levels = {},
	jackpot_time = 0,
	autoshow_day = 0,
}

M.runtime = {
	--- Окно колеса открыто: награда показывается в нем (счетчик догоняет после остановки)
	is_window_open = false,
	--- Идет вращение: смена суток ждет его конца
	is_spinning = false,
	--- В тестовом режиме автопоказ выключен (окно открылось бы посреди чужих сценариев)
	is_autoshow_enabled = true,
	--- Ждем награду за видео / конец покупки: кнопка ждет, смена суток тоже
	is_waiting = false,
	--- Ждем именно видео: окно не закрывается (награда пришла бы без показа). Покупка окно не держит:
	--- отложенная оплата Google Play может прийти через часы, купленный токен дождется нажатия «Крутить»
	is_waiting_video = false,
	--- Покупка прокрутки нажата в окне: после нее токен сразу тратится на прокрутку
	is_purchase_requested = false,
	--- Следующая прокрутка выпадет на этот сектор (читы, тесты)
	forced_sector = nil,
	--- Условие игры, когда колесо открыто игроку (M.set_unlock_condition)
	---@type (fun(config: fun.lucky_wheel.config): boolean)|nil
	unlock_condition = nil,
	--- В gamedata есть раздел lucky_wheel (игра с колесом); без него модуль спит
	is_configured = false,
	--- Идентификаторы (get_id)
	ids = nil,
	update_timer = 0,
}

---@type fun.lucky_wheel.config
local DEFAULT_CONFIG = {
	is_enabled = false,
	extra_spins_per_day = 5,
	extra_spin = "rewarded",
	jackpot_cooldown_hours = 24,
	free_sectors = {},
	extra_sectors = {},
}


--------------------------------------------------
--- Pure functions (unit tests)
--------------------------------------------------

--- Сектор по весам. Джекпот на перезарядке не выпадает (вес 0)
---@param sectors fun.lucky_wheel.sector_config[]
---@param is_jackpot_blocked boolean
---@param roll number Случайное число [0, 1)
---@return integer|nil
function M.pick_sector(sectors, is_jackpot_blocked, roll)
	local total = 0
	for _, sector in ipairs(sectors) do
		if not (sector.jackpot and is_jackpot_blocked) then
			total = total + sector.weight
		end
	end
	if total <= 0 then
		return nil
	end

	local point = roll * total
	local last = nil
	for index, sector in ipairs(sectors) do
		if not (sector.jackpot and is_jackpot_blocked) and sector.weight > 0 then
			last = index
			point = point - sector.weight
			if point < 0 then
				return index
			end
		end
	end
	return last
end

--- Награда сектора дополнительного набора в его столбце роста (последний столбец - потолок)
---@param sector fun.lucky_wheel.sector_config
---@param level integer Сколько раз сектор уже выпадал (0..)
---@return integer
function M.get_extra_value(sector, level)
	return sector.values[math.min(level + 1, #sector.values)]
end

--- Прошла ли перезарядка джекпота
---@param last_time number Когда выпал последний джекпот (секунды; 0 - не выпадал)
---@param now number
---@param cooldown_hours number 0 - без ограничения
---@return boolean
function M.is_jackpot_ready(last_time, now, cooldown_hours)
	return cooldown_hours <= 0 or last_time <= 0 or now - last_time >= cooldown_hours * 3600
end

--- Пора ли начинать новые сутки: только если дата выросла (перевод часов назад сброс не дает)
---@param saved_day integer
---@param today integer
---@return boolean
function M.is_new_day(saved_day, today)
	return today > saved_day
end


--------------------------------------------------
--- Private functions
--------------------------------------------------

---@return fun.lucky_wheel.config
local function get_config()
	return segmentation.get_module_config(MODULE_NAME, "wheel", DEFAULT_CONFIG)
end

--- Идентификатор из gamedata (раздел lucky_wheel) или DEFAULT_IDS. Читается один раз
---@param name string Ключ DEFAULT_IDS
---@return string
local function get_id(name)
	if not M.runtime.ids then
		local section = gamedata.get_module_config(MODULE_NAME, {}) or {}
		M.runtime.ids = {}
		for key, value in pairs(DEFAULT_IDS) do
			M.runtime.ids[key] = section[key] or value
		end
	end
	return M.runtime.ids[name]
end

--- Платный набор независимо от когорты: default + конфиг iap_config (как мержит segmentation)
---@return fun.lucky_wheel.sector_config[]
local function get_iap_sectors()
	local wheel = gamedata.get_module_config(MODULE_NAME, {}).wheel
	local config = tablex.override(wheel.configs[get_id("iap_config")], tablex.deepcopy(wheel.configs.default))
	return config.extra_sectors
end

local function save_and_notify()
	saver.save()
	M.on_changed:trigger()
end

local function reset_day(today)
	M.state.day = today
	M.state.spins_used = 0
	-- Без дыр: в сохранении (JSON) массив, а не объект со строковыми ключами
	M.state.sector_levels = {}
	for index = 1, #get_config().extra_sectors do
		M.state.sector_levels[index] = 0
	end
end

--- Новые сутки: сброс. Не посреди вращения и не пока ждем видео / покупку - прокрутка относится к суткам,
--- в которые началась. Игра без колеса (нет раздела в gamedata) сохранение не трогает
local function check_day()
	if M.runtime.is_spinning or M.runtime.is_waiting or not M.runtime.is_configured then
		return
	end
	local today = timex.get_date_code()
	if M.is_new_day(M.state.day, today) then
		logger:info("New day", { day = today })
		reset_day(today)
		save_and_notify()
	end
end

--- Джекпот на перезарядке. Часы переведены назад (последний джекпот «в будущем») - перезарядка считается заново
--- от текущего времени, а не до того момента
---@return boolean
local function is_jackpot_blocked()
	local now = timex.get_time()
	if M.state.jackpot_time > now then
		M.state.jackpot_time = now
	end
	return not M.is_jackpot_ready(M.state.jackpot_time, now, get_config().jackpot_cooldown_hours or 0)
end

---@return integer
local function get_level(index)
	return M.state.sector_levels[index] or 0
end

--- Набор следующей прокрутки
---@param spin_type string
---@return fun.lucky_wheel.sector_config[]
local function get_spin_sectors(spin_type)
	if spin_type == M.SPIN.FREE then
		return get_config().free_sectors
	end
	if spin_type == M.SPIN.IAP then
		return get_iap_sectors()
	end
	return get_config().extra_sectors
end

---@param spin_type string
---@return fun.lucky_wheel.result|nil
local function spin(spin_type)
	local is_free = spin_type == M.SPIN.FREE
	local sectors = get_spin_sectors(spin_type)

	local index = M.runtime.forced_sector or M.pick_sector(sectors, is_jackpot_blocked(), math.random())
	M.runtime.forced_sector = nil
	if not index then
		logger:error("No sector to pick", { spin_type = spin_type })
		return nil
	end

	local sector = sectors[index]
	local amount = is_free and sector.value or M.get_extra_value(sector, get_level(index))
	M.state.spins_used = M.state.spins_used + 1
	if not is_free then
		M.state.sector_levels[index] = math.min(get_level(index) + 1, #sector.values - 1)
	end
	if sector.jackpot then
		M.state.jackpot_time = timex.get_time()
	end

	-- Награда сразу в кошельке. В окне счетчик догоняет после остановки колеса, без окна - сразу
	wallet.add(sector.token, amount, REASON_CATEGORY, spin_type, M.runtime.is_window_open)
	saver.save()
	-- Купленная прокрутка на Yandex: облако сразу (не ждем троттлинга)
	if spin_type == M.SPIN.IAP then
		fun_yagames.flush()
	end

	---@type fun.lucky_wheel.result
	local result = {
		sector = index,
		token = sector.token,
		amount = amount,
		is_jackpot = sector.jackpot == true,
		spin_type = spin_type,
		spin_number = M.state.spins_used,
	}
	logger:info("Spin", result)
	M.on_spin:trigger(result)
	M.on_changed:trigger()
	return result
end

--- Купленный токен - на прокрутку (по нажатию «Крутить» или сразу после покупки из окна)
---@return boolean
local function spend_token()
	if M.runtime.is_spinning or M.get_spins_left() == 0 or not M.is_upgraded() then
		return false
	end
	if wallet.get(get_id("spin_token"), 0) <= 0 then
		return false
	end
	wallet.pay(get_id("spin_token"), 1, REASON_CATEGORY, M.SPIN.IAP)
	-- Покупка начислила токен с visual_later (окно «Награда» для прокрутки не открывается): видимое - вровень
	wallet.sync_visual(get_id("spin_token"))
	spin(M.SPIN.IAP)
	return true
end

local function on_rewarded_reward(placement_id)
	if placement_id ~= get_id("placement") then
		return
	end
	M.runtime.is_waiting = false
	M.runtime.is_waiting_video = false
	if M.get_spins_left() == 0 then
		logger:warn("Rewarded reward without spins left")
		M.on_changed:trigger()
		return
	end
	spin(M.SPIN.REWARDED)
end

local function on_rewarded_close(placement_id)
	if placement_id ~= get_id("placement") or not M.runtime.is_waiting then
		return
	end
	-- Провайдер может прислать награду после close (dummy так и делает): ждем кадр
	timer.delay(0, false, function()
		if M.runtime.is_waiting then
			M.runtime.is_waiting = false
			M.runtime.is_waiting_video = false
			check_day()
			M.on_changed:trigger()
		end
	end)
end

---@param lot fun.iapservice.lot
local function on_purchase_start(lot)
	if lot and lot.sku == get_id("sku") and M.runtime.is_purchase_requested then
		M.runtime.is_waiting = true
		M.on_changed:trigger()
	end
end

---@param lot fun.iapservice.lot|nil
local function on_purchase_end(success, lot)
	if lot and lot.sku ~= get_id("sku") then
		return
	end
	local is_requested = M.runtime.is_purchase_requested
	M.runtime.is_purchase_requested = false
	M.runtime.is_waiting = false
	-- Покупка нажата в окне и прошла - сразу крутим; иначе (восстановлена при старте, подтвердилась позже)
	-- токен ждет нажатия «Крутить»
	if success and is_requested and M.runtime.is_window_open then
		spend_token()
	end
	check_day()
	M.on_changed:trigger()
end

local function on_purchase_cancelled()
	M.runtime.is_purchase_requested = false
	if M.runtime.is_waiting then
		M.runtime.is_waiting = false
		check_day()
	end
	M.on_changed:trigger()
end

local function on_token_change(token_id)
	if token_id == get_id("spin_token") then
		M.on_changed:trigger()
	end
end

local function on_cohort_changed()
	M.on_changed:trigger()
end

--- Сохранение заменено (облако Yandex после локального): сутки и подписи - по новому состоянию
local function on_state_loaded()
	check_day()
	M.on_changed:trigger()
end


--------------------------------------------------
--- Public API
--------------------------------------------------

---@return fun.lucky_wheel.config
function M.get_config()
	return get_config()
end

--- Когда колесо открыто игроку - решает игра (например, по пройденным уровням и config.unlock_after_level).
--- Вызывать до инициализации FUN или в fun_init своего модуля. Без условия колесо открыто, если включено в конфиге
---@param condition (fun(config: fun.lucky_wheel.config): boolean)|nil
function M.set_unlock_condition(condition)
	M.runtime.unlock_condition = condition
end

--- Колесо открыто игроку: включено в конфиге и выполнено условие игры
---@return boolean
function M.is_unlocked()
	local config = get_config()
	if not config.is_enabled then
		return false
	end
	return not M.runtime.unlock_condition or M.runtime.unlock_condition(config)
end

---@return integer
function M.get_spins_total()
	return 1 + get_config().extra_spins_per_day
end

---@return integer
function M.get_spins_used()
	return math.min(M.state.spins_used, M.get_spins_total())
end

---@return integer
function M.get_spins_left()
	return M.get_spins_total() - M.get_spins_used()
end

--- Бесплатная прокрутка за сутки еще не сделана
---@return boolean
function M.is_free_available()
	return M.state.spins_used == 0
end

--- Колесо улучшено: бесплатная прокрутка сделана, на колесе дополнительный набор
---@return boolean
function M.is_upgraded()
	return M.state.spins_used > 0
end

--- Купленных, еще не сыгранных прокруток
---@return integer
function M.get_paid_spins()
	return wallet.get(get_id("spin_token"), 0)
end

--- Тип следующей прокрутки: бесплатная, купленный токен (в любой когорте), иначе - по когорте
---@return string M.SPIN
function M.get_next_spin_type()
	if M.is_free_available() then
		return M.SPIN.FREE
	end
	if M.get_paid_spins() > 0 then
		return M.SPIN.IAP
	end
	return get_config().extra_spin
end

--- Сектора колеса в текущем состоянии: бесплатный набор или набор следующей прокрутки с ростом
---@param is_upgraded boolean|nil По умолчанию - текущее состояние
---@return fun.lucky_wheel.sector[]
function M.get_sectors(is_upgraded)
	if is_upgraded == nil then
		is_upgraded = M.is_upgraded()
	end
	local result = {}
	if not is_upgraded then
		for _, sector in ipairs(get_config().free_sectors) do
			table.insert(result, { token = sector.token, amount = sector.value, is_jackpot = sector.jackpot == true })
		end
		return result
	end
	local spin_type = M.get_next_spin_type()
	local sectors = get_spin_sectors(spin_type == M.SPIN.FREE and get_config().extra_spin or spin_type)
	for index, sector in ipairs(sectors) do
		table.insert(result, {
			token = sector.token,
			amount = M.get_extra_value(sector, get_level(index)),
			is_jackpot = sector.jackpot == true,
		})
	end
	return result
end

--- Лот покупки прокрутки
---@return string
function M.get_sku()
	return get_id("sku")
end

--- Плейсмент rewarded-видео прокрутки
---@return string
function M.get_placement()
	return get_id("placement")
end

--- Токен купленной прокрутки
---@return string
function M.get_spin_token()
	return get_id("spin_token")
end

--- Продукт прокрутки из стора (цена), nil - цена еще не загружена
---@return fun.iap.product|nil
function M.get_product()
	local lot = iapservice.get_lot(get_id("sku"))
	return lot and lot.product
end

--- Можно ли крутить сейчас
---@return string M.STATUS
function M.get_spin_status()
	if not M.is_unlocked() then
		return M.STATUS.LOCKED
	end
	if M.get_spins_left() == 0 then
		return M.STATUS.DONE
	end
	local spin_type = M.get_next_spin_type()
	-- Пока идет видео, adsservice отвечает «уже показывается»: это не «нет видео» (кнопку блокирует ожидание)
	if spin_type == M.SPIN.FREE or M.get_paid_spins() > 0 or M.runtime.is_waiting then
		return M.STATUS.READY
	end
	if spin_type == M.SPIN.IAP then
		return M.get_product() and M.STATUS.READY or M.STATUS.NO_PRICE
	end
	if adsservice.can_show_rewarded(get_id("placement")) and adsservice.is_rewarded_ready() then
		return M.STATUS.READY
	end
	return M.STATUS.NO_AD
end

--- Нажата «Крутить»: бесплатная прокрутка и купленный токен - сразу; видео и покупка - запуск,
--- результат придет в on_spin
function M.request_spin()
	check_day()
	if M.get_spin_status() ~= M.STATUS.READY or M.runtime.is_waiting or M.runtime.is_spinning then
		return
	end

	local spin_type = M.get_next_spin_type()
	if spin_type == M.SPIN.FREE then
		spin(M.SPIN.FREE)
		return
	end

	if spin_type == M.SPIN.IAP then
		if spend_token() then
			return
		end
		-- Ждать начинаем с начала покупки (on_purchase_start): покупка может и не начаться
		M.runtime.is_purchase_requested = true
		iapservice.purchase(get_id("sku"), REASON_CATEGORY)
		return
	end

	if adsservice.show_rewarded(get_id("placement")) then
		M.runtime.is_waiting = true
		M.runtime.is_waiting_video = true
		M.on_changed:trigger()
	else
		M.on_unavailable:trigger(M.STATUS.NO_AD)
	end
end

--- Ждем награду за видео / покупку (кнопка заблокирована)
---@return boolean
function M.is_waiting()
	return M.runtime.is_waiting
end

--- Ждем награду за видео (окно не закрывается)
---@return boolean
function M.is_waiting_video()
	return M.runtime.is_waiting_video
end

--- Крутить нельзя - нет рекламы или цены (окно сообщает раз за открытие, аналитика)
---@param reason string M.STATUS
function M.notify_unavailable(reason)
	M.on_unavailable:trigger(reason)
end

--- Секунд до сброса в полночь
---@return integer
function M.get_seconds_to_reset()
	return timex.get_seconds_until_new_day()
end

--- Автопоказ при входе в HUD: раз в сутки, пока бесплатная прокрутка не сделана. Отмечает показ
---@return boolean
function M.take_autoshow()
	check_day()
	if not M.runtime.is_autoshow_enabled or not M.is_unlocked() or not M.is_free_available() then
		return false
	end
	if M.state.autoshow_day == M.state.day then
		return false
	end
	M.state.autoshow_day = M.state.day
	saver.save()
	return true
end

--- Окно открылось / закрылось
---@param is_open boolean
---@param source string|nil Откуда открыто (аналитика): "auto", "button"
---@param spins integer|nil Прокруток за открытие (аналитика, при закрытии)
function M.set_window_open(is_open, source, spins)
	M.runtime.is_window_open = is_open
	-- Видео или покупка, от которых не пришло ни одного события, не блокируют кнопку навсегда
	M.runtime.is_waiting = false
	M.runtime.is_waiting_video = false
	M.runtime.is_spinning = false
	if is_open then
		check_day()
		M.on_opened:trigger(source)
	else
		M.runtime.is_purchase_requested = false
		M.on_closed:trigger(spins or 0)
		check_day()
	end
end

--- Окно крутит колесо: смена суток подождет
---@param is_spinning boolean
function M.set_spinning(is_spinning)
	M.runtime.is_spinning = is_spinning
	if not is_spinning then
		check_day()
	end
end

--- Включить/выключить автопоказ (тестовый режим)
---@param is_enabled boolean
function M.set_autoshow_enabled(is_enabled)
	M.runtime.is_autoshow_enabled = is_enabled
end

--- Следующая прокрутка выпадет на сектор (читы, тесты)
---@param index integer|nil
function M.force_next_sector(index)
	M.runtime.forced_sector = index
end

--- Сбросить сутки (читы, тесты): бесплатная прокрутка снова доступна, автопоказ и джекпот тоже
function M.reset_day()
	reset_day(timex.get_date_code())
	M.state.autoshow_day = 0
	M.state.jackpot_time = 0
	save_and_notify()
end


--------------------------------------------------
--- FUN Callback functions
--------------------------------------------------

function M.fun_init()
	M.runtime.is_configured = gamedata.get_module_config(MODULE_NAME, nil) ~= nil
	saver.bind_save_state(SAVE_KEY, M.state)
	saver.on_state_loaded:subscribe(on_state_loaded)
	wallet.on_change:subscribe(on_token_change)
	adsservice.on_rewarded_reward:subscribe(on_rewarded_reward)
	adsservice.on_rewarded_close:subscribe(on_rewarded_close)
	iapservice.on_purchase_start:subscribe(on_purchase_start)
	iapservice.on_purchase_end:subscribe(on_purchase_end)
	iapservice.on_purchase_cancelled:subscribe(on_purchase_cancelled)
	events.subscribe(const.EVENTS.SEGMENTATION_COHORT_CHANGED, on_cohort_changed)
end


function M.fun_post_init()
	check_day()
end


function M.fun_update(dt)
	M.runtime.update_timer = M.runtime.update_timer + dt
	if M.runtime.update_timer < UPDATE_INTERVAL then
		return
	end
	M.runtime.update_timer = 0
	check_day()
end


function M.fun_final()
	saver.on_state_loaded:unsubscribe(on_state_loaded)
	wallet.on_change:unsubscribe(on_token_change)
	adsservice.on_rewarded_reward:unsubscribe(on_rewarded_reward)
	adsservice.on_rewarded_close:unsubscribe(on_rewarded_close)
	iapservice.on_purchase_start:unsubscribe(on_purchase_start)
	iapservice.on_purchase_end:unsubscribe(on_purchase_end)
	iapservice.on_purchase_cancelled:unsubscribe(on_purchase_cancelled)
	events.unsubscribe(const.EVENTS.SEGMENTATION_COHORT_CHANGED, on_cohort_changed)
end


return M
