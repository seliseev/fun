--- FUN Module: lucky_wheel
--- Ежедневное колесо удачи (README «Lucky wheel»): каждый день 1 бесплатная прокрутка и extra_spins_per_day
--- дополнительных - за rewarded-видео или (конфиг с extra_spin = "iap") за покупку. Первая прокрутка - по
--- бесплатному набору, после нее колесо улучшается до дополнительного набора; на нем выпавший сектор переходит в
--- следующий столбец своих values. Джекпот - не чаще раза в jackpot_cooldown_hours. Правила - fun.lucky_wheel.core.
---
--- Два режима:
--- - локальный (по умолчанию): конфиг из gamedata (когорты segmentation), состояние в сохранении, сутки до
---   локальной полуночи, награда - wallet.add. Результат выбирается и начисляется до анимации: закрытие игры
---   посреди вращения ничего не теряет;
--- - серверный (M.set_server до инициализации FUN): конфиг, состояние, сутки (UTC) и начисление - на сервере
---   (fun/lucky_wheel/nakama.lua), модуль шлет RPC и зеркалит кошелек из ответа. Прокрутка асинхронная:
---   пока ждем ответ, кнопка заблокирована (is_waiting), без сети - STATUS.OFFLINE.
---
--- Купленная прокрутка - токен spin_token: тратится только прокруткой и всегда играет по платному набору
--- (даже если игрок уже выпал из когорты платящих). Модуль хранит состояние и крутит; окно колеса (в игре) только
--- показывает результат. Когда колесо открыто игроку, решает игра: M.set_unlock_condition.
---
--- gamedata, раздел lucky_wheel:
---   placement   - плейсмент rewarded-видео (по умолчанию "lucky_wheel")
---   sku         - лот покупки прокрутки, выдает spin_token (по умолчанию "lucky_wheel_spin")
---   spin_token  - токен купленной прокрутки (по умолчанию "wheel_spin")
---   iap_config  - id конфига в wheel.configs с платным набором (по умолчанию "iap"), локальный режим
---   wheel       - конфиг по когортам (segmentation): fun.lucky_wheel.config, локальный режим

local log = require("fun.libs.log")
local event = require("event.event")
local events = require("event.events")
local timex = require("fun.libs.timex")
local tablex = require("fun.libs.tablex")

local const = require("fun.const")
local core = require("fun.lucky_wheel.core")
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
--- Серверный режим: купленный токен еще не дошел до сервера - повторить прокрутку раз в столько секунд
local PAID_RETRY_SEC = 2
--- ... не дольше стольких секунд (дальше токен ждет нажатия «Крутить»)
local PAID_RETRY_MAX_SEC = 30
--- Серверный режим: после неудачной загрузки на новых сутках - повтор не раньше, чем через столько секунд
local RELOAD_RETRY_SEC = 30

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

---@class fun.lucky_wheel.server_options
---@field rpc fun(name: string, request: table, callback: fun(response: table|nil, error: table|nil)) RPC игры: error - { message, code }
---@field rpc_prefix string|nil Префикс RPC, по умолчанию "lucky_wheel" (как в fun/lucky_wheel/nakama.lua)
---@field on_wallet fun(server_wallet: table, visual_later: boolean)|nil Зеркало кошелька; по умолчанию wallet.apply_server

---@class fun.lucky_wheel.state: fun.lucky_wheel.wheel_state
---@field autoshow_day integer Сутки последнего автопоказа

---@class fun.lucky_wheel
local M = {}

--- Тип прокрутки
M.SPIN = core.SPIN

--- Почему крутить нельзя (M.get_spin_status)
M.STATUS = {
	READY = "ready",
	DONE = "done",
	NO_AD = "no_ad",
	NO_PRICE = "no_price",
	LOCKED = "locked",
	--- Серверный режим: нет связи с сервером или состояние еще не загружено
	OFFLINE = "offline",
}

--- Состояние изменилось (сутки, когорта, прокрутка, токен покупки, ответ сервера) - перерисовать UI
M.on_changed = event.create()
--- Прокрутка выполнена, награда уже в кошельке (визуально позже, если окно открыто): result
M.on_spin = event.create()
--- Окно колеса открылось (аналитика): source ("auto", "button")
M.on_opened = event.create()
--- Окно закрыто (аналитика): spins - прокруток за это открытие
M.on_closed = event.create()
--- Крутить нельзя - нет рекламы, цены или сервера (аналитика): reason (M.STATUS)
M.on_unavailable = event.create()

--- Сохранение. В серверном режиме из него используется только autoshow_day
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
	--- Серверный режим: ждем ответ на прокрутку
	is_requesting = false,
	--- Покупка прокрутки нажата в окне: после нее токен сразу тратится на прокрутку
	is_purchase_requested = false,
	--- Покупка из окна прошла: крутим, как только токен окажется в кошельке (на сервере - может позже)
	is_paid_spin_pending = false,
	paid_pending_sec = 0,
	--- Следующая прокрутка выпадет на этот сектор (читы, тесты)
	forced_sector = nil,
	--- Условие игры, когда колесо открыто игроку (M.set_unlock_condition)
	---@type (fun(config: fun.lucky_wheel.config): boolean)|nil
	unlock_condition = nil,
	--- В gamedata есть раздел lucky_wheel или задан сервер; иначе модуль спит
	is_configured = false,
	--- Идентификаторы (get_id)
	ids = nil,
	update_timer = 0,
	---@type fun.lucky_wheel.server_options|nil
	server = nil,
	--- Серверный режим: последнее состояние с сервера
	remote = {
		is_loaded = false,
		is_loading = false,
		---@type fun.lucky_wheel.config|nil
		config = nil,
		---@type fun.lucky_wheel.wheel_state|nil
		state = nil,
		--- Время устройства, когда сервер сбросит сутки
		reset_at = 0,
	},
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
--- Pure functions (unit tests) - fun.lucky_wheel.core
--------------------------------------------------

M.pick_sector = core.pick_sector
M.get_extra_value = core.get_extra_value
M.is_jackpot_ready = core.is_jackpot_ready
M.is_new_day = core.is_new_day


--------------------------------------------------
--- Private functions
--------------------------------------------------

---@return boolean
local function is_server()
	return M.runtime.server ~= nil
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
---@return fun.lucky_wheel.sector_config[]|nil
local function get_iap_sectors()
	local section = gamedata.get_module_config(MODULE_NAME, {}) or {}
	local wheel = section.wheel
	if not wheel or not wheel.configs or not wheel.configs[get_id("iap_config")] then
		return nil
	end
	local config = tablex.override(wheel.configs[get_id("iap_config")], tablex.deepcopy(wheel.configs.default or {}))
	return config.extra_sectors
end

--- Конфиг игрока: с сервера или когорта из gamedata (+ iap_sectors)
---@return fun.lucky_wheel.config
local function get_config()
	if is_server() then
		return M.runtime.remote.config or DEFAULT_CONFIG
	end
	local config = segmentation.get_module_config(MODULE_NAME, "wheel", DEFAULT_CONFIG)
	local result = {}
	for key, value in pairs(config) do
		result[key] = value
	end
	result.iap_sectors = get_iap_sectors()
	return result
end

---@return fun.lucky_wheel.wheel_state
local function get_state()
	if is_server() then
		return M.runtime.remote.state or core.new_state()
	end
	return M.state
end

---@return integer
local function get_paid_spins()
	return wallet.get(get_id("spin_token"), 0)
end

local function save_and_notify()
	saver.save()
	M.on_changed:trigger()
end

--- Вращение, видео, покупка или ответ сервера: прокрутка относится к суткам, в которые началась
---@return boolean
local function is_busy()
	return M.runtime.is_spinning or M.runtime.is_waiting or M.runtime.is_requesting
end

---@param server_wallet table|nil
local function apply_wallet(server_wallet)
	if not server_wallet then
		return
	end
	local visual_later = M.runtime.is_window_open
	if M.runtime.server.on_wallet then
		M.runtime.server.on_wallet(server_wallet, visual_later)
	else
		wallet.apply_server(server_wallet, visual_later, REASON_CATEGORY, "sync")
	end
end

--- Ответ сервера: { config, state, reset_in, wallet }
---@param response table
local function apply_remote(response)
	local remote = M.runtime.remote
	remote.config = response.config or remote.config
	remote.state = response.state or remote.state
	if remote.state and type(remote.state.sector_levels) ~= "table" then
		remote.state.sector_levels = {}
	end
	remote.reset_at = timex.get_time() + (response.reset_in or 0)
	remote.is_loaded = remote.config ~= nil and remote.state ~= nil
	apply_wallet(response.wallet)
end

---@param name string
---@return string
local function rpc_name(name)
	return (M.runtime.server.rpc_prefix or MODULE_NAME) .. "_" .. name
end

--- Серверный режим: загрузить состояние (вход, новые сутки, ошибка прокрутки)
---@param callback fun(is_ok: boolean)|nil
local function load_remote(callback)
	local remote = M.runtime.remote
	if remote.is_loading then
		if callback then
			callback(false)
		end
		return
	end
	remote.is_loading = true
	M.runtime.server.rpc(rpc_name("state"), {}, function(response)
		remote.is_loading = false
		if response then
			apply_remote(response)
		end
		M.on_changed:trigger()
		if callback then
			callback(response ~= nil)
		end
	end)
end

--- Новые сутки: локально - сброс по дате; на сервере - перезагрузка, когда прошел reset_in
local function check_day()
	if is_busy() or not M.runtime.is_configured then
		return
	end
	if is_server() then
		local remote = M.runtime.remote
		if remote.is_loaded and timex.get_time() >= remote.reset_at then
			logger:info("New day (server)")
			-- Без ответа не спрашиваем каждую секунду; ответ выставит настоящий reset_at
			remote.reset_at = timex.get_time() + RELOAD_RETRY_SEC
			load_remote()
		end
		return
	end
	local today = timex.get_date_code()
	if core.check_day(M.state, get_config(), today) then
		logger:info("New day", { day = today })
		save_and_notify()
	end
end

---@param result fun.lucky_wheel.result
local function finish_spin(result)
	logger:info("Spin", result)
	M.on_spin:trigger(result)
	M.on_changed:trigger()
end

--- Локальная прокрутка: правила, токен, награда, сохранение - сразу
---@param spin_type string
local function spin_local(spin_type)
	local forced = M.runtime.forced_sector
	M.runtime.forced_sector = nil
	local result, error_code = core.spin(M.state, get_config(), spin_type, get_paid_spins(), timex.get_time(),
		math.random(), forced)
	if not result then
		logger:error("Spin failed", { spin_type = spin_type, error = error_code })
		M.on_changed:trigger()
		return
	end
	if spin_type == M.SPIN.IAP then
		M.runtime.is_paid_spin_pending = false
		wallet.pay(get_id("spin_token"), 1, REASON_CATEGORY, M.SPIN.IAP)
		-- Покупка начислила токен с visual_later (окно «Награда» для прокрутки не открывается): видимое - вровень
		wallet.sync_visual(get_id("spin_token"))
	end
	-- Награда сразу в кошельке. В окне счетчик догоняет после остановки колеса, без окна - сразу
	wallet.add(result.token, result.amount, REASON_CATEGORY, spin_type, M.runtime.is_window_open)
	saver.save()
	-- Купленная прокрутка на Yandex: облако сразу (не ждем троттлинга)
	if spin_type == M.SPIN.IAP then
		fun_yagames.flush()
	end
	finish_spin(result)
end

--- Серверная прокрутка: результат придет в on_spin после ответа
---@param spin_type string
local function spin_server(spin_type)
	local request = { spin_type = spin_type, sector = M.runtime.forced_sector }
	M.runtime.forced_sector = nil
	M.runtime.is_requesting = true
	M.on_changed:trigger()
	M.runtime.server.rpc(rpc_name("spin"), request, function(response, err)
		M.runtime.is_requesting = false
		if response and response.result then
			if spin_type == M.SPIN.IAP then
				M.runtime.is_paid_spin_pending = false
			end
			apply_remote(response)
			finish_spin(response.result)
			return
		end
		local message = err and err.message or "offline"
		logger:warn("Spin failed", { spin_type = spin_type, error = message })
		-- Купленный токен еще не дошел до сервера: ждем его (on_token_change, повтор в fun_update)
		if not (spin_type == M.SPIN.IAP and message == core.ERROR.NO_TOKEN) then
			M.runtime.is_paid_spin_pending = false
		end
		if not err or not err.code then
			M.on_unavailable:trigger(M.STATUS.OFFLINE)
		end
		-- Состояние могло разойтись (другие сутки, прокрутка с другого устройства): перечитать
		load_remote()
	end)
end

---@param spin_type string
local function spin(spin_type)
	if is_server() then
		spin_server(spin_type)
	else
		spin_local(spin_type)
	end
end

--- Купленный токен - на прокрутку (по нажатию «Крутить» или после покупки из окна)
---@return boolean
local function spend_token()
	local state = get_state()
	if is_busy() or core.get_spins_left(state, get_config()) == 0 or not core.is_upgraded(state) then
		return false
	end
	if get_paid_spins() <= 0 then
		return false
	end
	spin(M.SPIN.IAP)
	return true
end

--- Покупка из окна прошла: крутим, когда токен в кошельке
local function try_paid_spin()
	if not M.runtime.is_paid_spin_pending then
		return
	end
	if not M.runtime.is_window_open then
		M.runtime.is_paid_spin_pending = false
		return
	end
	spend_token()
end

local function on_rewarded_reward(placement_id)
	if placement_id ~= get_id("placement") then
		return
	end
	M.runtime.is_waiting = false
	M.runtime.is_waiting_video = false
	if core.get_spins_left(get_state(), get_config()) == 0 then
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
	-- Покупка нажата в окне и прошла - крутим, как только токен в кошельке; иначе (восстановлена при старте,
	-- подтвердилась позже) токен ждет нажатия «Крутить»
	if success and is_requested and M.runtime.is_window_open then
		M.runtime.is_paid_spin_pending = true
		M.runtime.paid_pending_sec = 0
		try_paid_spin()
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
		try_paid_spin()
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

--- Серверный режим: пока покупка из окна ждет токен на сервере - повторяем прокрутку
---@param dt number
local function update_paid_pending(dt)
	if not M.runtime.is_paid_spin_pending or is_busy() then
		return
	end
	M.runtime.paid_pending_sec = M.runtime.paid_pending_sec + dt
	if M.runtime.paid_pending_sec > PAID_RETRY_MAX_SEC then
		M.runtime.is_paid_spin_pending = false
		M.on_changed:trigger()
	elseif math.floor(M.runtime.paid_pending_sec) % PAID_RETRY_SEC == 0 then
		try_paid_spin()
	end
end


--------------------------------------------------
--- Public API
--------------------------------------------------

--- Серверный режим: колесо крутит сервер (fun/lucky_wheel/nakama.lua). Вызывать до инициализации FUN.
--- Состояние загружает M.refresh() - игра зовет его после входа на сервер
---@param options fun.lucky_wheel.server_options
function M.set_server(options)
	M.runtime.server = options
end

--- Серверный режим: загрузить состояние с сервера (после входа, при открытии окна). Локально - сразу true
---@param callback fun(is_ok: boolean)|nil
function M.refresh(callback)
	if not is_server() then
		if callback then
			callback(true)
		end
		return
	end
	load_remote(callback)
end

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

--- Серверный режим: состояние с сервера получено. Локально - всегда
---@return boolean
function M.is_loaded()
	return not is_server() or M.runtime.remote.is_loaded
end

---@return integer
function M.get_spins_total()
	return core.get_spins_total(get_config())
end

---@return integer
function M.get_spins_used()
	return core.get_spins_used(get_state(), get_config())
end

---@return integer
function M.get_spins_left()
	return core.get_spins_left(get_state(), get_config())
end

--- Бесплатная прокрутка за сутки еще не сделана
---@return boolean
function M.is_free_available()
	return core.is_free_available(get_state())
end

--- Колесо улучшено: бесплатная прокрутка сделана, на колесе дополнительный набор
---@return boolean
function M.is_upgraded()
	return core.is_upgraded(get_state())
end

--- Купленных, еще не сыгранных прокруток
---@return integer
function M.get_paid_spins()
	return get_paid_spins()
end

--- Тип следующей прокрутки: бесплатная, купленный токен (в любой когорте), иначе - по когорте
---@return string M.SPIN
function M.get_next_spin_type()
	return core.get_spin_type(get_state(), get_config(), get_paid_spins())
end

--- Сектора колеса в текущем состоянии: бесплатный набор или набор следующей прокрутки с ростом
---@param is_upgraded boolean|nil По умолчанию - текущее состояние
---@return fun.lucky_wheel.sector[]
function M.get_sectors(is_upgraded)
	return core.get_sectors(get_state(), get_config(), get_paid_spins(), is_upgraded)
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
	if not M.is_loaded() then
		return M.STATUS.OFFLINE
	end
	if not M.is_unlocked() then
		return M.STATUS.LOCKED
	end
	if M.get_spins_left() == 0 then
		return M.STATUS.DONE
	end
	local spin_type = M.get_next_spin_type()
	-- Пока идет видео, adsservice отвечает «уже показывается»: это не «нет видео» (кнопку блокирует ожидание)
	if spin_type == M.SPIN.FREE or get_paid_spins() > 0 or is_busy() then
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

--- Нажата «Крутить»: бесплатная прокрутка и купленный токен - сразу (на сервере - по ответу); видео и
--- покупка - запуск, результат придет в on_spin
function M.request_spin()
	check_day()
	if M.get_spin_status() ~= M.STATUS.READY or is_busy() then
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

--- Ждем награду за видео / покупку / ответ сервера (кнопка заблокирована)
---@return boolean
function M.is_waiting()
	return M.runtime.is_waiting or M.runtime.is_requesting or M.runtime.is_paid_spin_pending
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

--- Секунд до сброса суток (локально - до полуночи устройства, на сервере - до границы суток сервера)
---@return integer
function M.get_seconds_to_reset()
	if is_server() then
		return math.max(0, math.ceil(M.runtime.remote.reset_at - timex.get_time()))
	end
	return timex.get_seconds_until_new_day()
end

--- Автопоказ при входе в HUD: раз в сутки, пока бесплатная прокрутка не сделана. Отмечает показ
---@return boolean
function M.take_autoshow()
	check_day()
	if not M.runtime.is_autoshow_enabled or not M.is_loaded() or not M.is_unlocked() or not M.is_free_available() then
		return false
	end
	local day = get_state().day
	if M.state.autoshow_day == day then
		return false
	end
	M.state.autoshow_day = day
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
		M.runtime.is_paid_spin_pending = false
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

--- Следующая прокрутка выпадет на сектор (читы, тесты; сервер принимает только в dev)
---@param index integer|nil
function M.force_next_sector(index)
	M.runtime.forced_sector = index
end

--- Сбросить сутки (читы, тесты): бесплатная прокрутка снова доступна, автопоказ и джекпот тоже.
--- На сервере - RPC <prefix>_reset (только dev)
---@param callback fun(is_ok: boolean)|nil
function M.reset_day(callback)
	M.state.autoshow_day = 0
	if is_server() then
		saver.save()
		M.runtime.server.rpc(rpc_name("reset"), {}, function(response)
			if response then
				apply_remote(response)
			end
			M.on_changed:trigger()
			if callback then
				callback(response ~= nil)
			end
		end)
		return
	end
	core.reset_day(M.state, get_config(), timex.get_date_code())
	M.state.jackpot_time = 0
	save_and_notify()
	if callback then
		callback(true)
	end
end


--------------------------------------------------
--- FUN Callback functions
--------------------------------------------------

function M.fun_init()
	M.runtime.is_configured = is_server() or gamedata.get_module_config(MODULE_NAME, nil) ~= nil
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
	local elapsed = M.runtime.update_timer
	M.runtime.update_timer = 0
	check_day()
	update_paid_pending(elapsed)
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
