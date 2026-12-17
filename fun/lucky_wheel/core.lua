--- Правила колеса удачи (README «Lucky wheel»): чистый Lua 5.1 без Defold, FUN и Nakama.
--- Один и тот же файл крутит колесо на клиенте (fun.modules.lucky_wheel, локальный режим) и на сервере
--- (fun/lucky_wheel/nakama.lua): выбор сектора по весам, улучшение после бесплатной прокрутки, рост секторов,
--- перезарядка джекпота, сутки. Время, дату и случайное число передает вызывающий - здесь их нет.
---
--- Конфиг (fun.lucky_wheel.config) - уже выбранный для игрока: набор когорты, iap_sectors - платный набор
--- (без него платная прокрутка играет по extra_sectors).

---@class fun.lucky_wheel.sector_config
---@field token string Токен награды
---@field weight number|nil Вес выпадения в своем наборе (клиенту с сервера не приходит)
---@field value integer|nil Награда (бесплатный набор)
---@field values integer[]|nil Награда по столбцам роста (дополнительный набор)
---@field jackpot boolean|nil Сектор джекпота (узкий, сумма скрыта, не чаще раза в jackpot_cooldown_hours)

---@class fun.lucky_wheel.config
---@field is_enabled boolean
---@field unlock_after_level integer|nil Порог открытия для условия игры (lucky_wheel.set_unlock_condition)
---@field extra_spins_per_day integer Дополнительных прокруток в день
---@field extra_spin string Тип дополнительной прокрутки: SPIN.REWARDED / SPIN.IAP
---@field jackpot_cooldown_hours number Джекпот не чаще раза в столько часов (0 - без ограничения)
---@field free_sectors fun.lucky_wheel.sector_config[] Бесплатный набор
---@field extra_sectors fun.lucky_wheel.sector_config[] Дополнительный набор
---@field iap_sectors fun.lucky_wheel.sector_config[]|nil Платный набор (по нему играет любой купленный токен)

---@class fun.lucky_wheel.wheel_state
---@field day integer Сутки прокруток (YYYYMMDD)
---@field spins_used integer Прокруток за сутки
---@field sector_levels integer[] Столбец роста каждого сектора дополнительного набора
---@field jackpot_time number Когда последний раз выпал джекпот (секунды; 0 - не выпадал)

---@class fun.lucky_wheel.sector
---@field token string
---@field amount integer
---@field is_jackpot boolean

---@class fun.lucky_wheel.result
---@field sector integer Индекс сектора
---@field token string
---@field amount integer
---@field is_jackpot boolean
---@field spin_type string SPIN
---@field spin_number integer Номер прокрутки за день (1..)

local M = {}

--- Тип прокрутки
M.SPIN = {
	FREE = "free",
	REWARDED = "rewarded",
	IAP = "iap",
}

--- Почему прокрутка не выполнена (M.check_spin, ответ сервера)
M.ERROR = {
	--- Прокрутки за сутки кончились
	DONE = "done",
	--- Этот тип сейчас не играет: бесплатная уже сделана, дополнительная - до бесплатной или не та по конфигу
	WRONG_TYPE = "wrong_type",
	--- Платная прокрутка без купленного токена
	NO_TOKEN = "no_token",
	--- Колесо выключено в конфиге
	DISABLED = "disabled",
	--- Ни один сектор не может выпасть (веса 0)
	NO_SECTOR = "no_sector",
}

---@return fun.lucky_wheel.wheel_state
function M.new_state()
	return { day = 0, spins_used = 0, sector_levels = {}, jackpot_time = 0 }
end

--- Сектор по весам. Джекпот на перезарядке не выпадает (вес 0)
---@param sectors fun.lucky_wheel.sector_config[]
---@param is_jackpot_blocked boolean
---@param roll number Случайное число [0, 1)
---@return integer|nil
function M.pick_sector(sectors, is_jackpot_blocked, roll)
	local total = 0
	for _, sector in ipairs(sectors) do
		if not (sector.jackpot and is_jackpot_blocked) then
			total = total + (sector.weight or 0)
		end
	end
	if total <= 0 then
		return nil
	end

	local point = roll * total
	local last = nil
	for index, sector in ipairs(sectors) do
		if not (sector.jackpot and is_jackpot_blocked) and (sector.weight or 0) > 0 then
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

--- Новые сутки: прокрутки и рост с нуля. Время джекпота не трогаем - перезарядка идет в реальном времени
---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@param today integer
function M.reset_day(state, config, today)
	state.day = today
	state.spins_used = 0
	-- Без дыр: в сохранении (JSON) массив, а не объект со строковыми ключами
	state.sector_levels = {}
	for index = 1, #config.extra_sectors do
		state.sector_levels[index] = 0
	end
end

--- Сбросить сутки, если дата выросла
---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@param today integer
---@return boolean Сутки сброшены
function M.check_day(state, config, today)
	if M.is_new_day(state.day, today) then
		M.reset_day(state, config, today)
		return true
	end
	return false
end

--- Джекпот на перезарядке. Часы переведены назад (последний джекпот «в будущем») - перезарядка считается заново
--- от текущего времени, а не до того момента (state меняется)
---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@param now number
---@return boolean
function M.is_jackpot_blocked(state, config, now)
	if state.jackpot_time > now then
		state.jackpot_time = now
	end
	return not M.is_jackpot_ready(state.jackpot_time, now, config.jackpot_cooldown_hours or 0)
end

---@param config fun.lucky_wheel.config
---@return integer
function M.get_spins_total(config)
	return 1 + config.extra_spins_per_day
end

---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@return integer
function M.get_spins_used(state, config)
	return math.min(state.spins_used, M.get_spins_total(config))
end

---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@return integer
function M.get_spins_left(state, config)
	return M.get_spins_total(config) - M.get_spins_used(state, config)
end

--- Бесплатная прокрутка за сутки еще не сделана
---@param state fun.lucky_wheel.wheel_state
---@return boolean
function M.is_free_available(state)
	return state.spins_used == 0
end

--- Колесо улучшено: бесплатная прокрутка сделана, на колесе дополнительный набор
---@param state fun.lucky_wheel.wheel_state
---@return boolean
function M.is_upgraded(state)
	return state.spins_used > 0
end

---@param state fun.lucky_wheel.wheel_state
---@param index integer
---@return integer
function M.get_level(state, index)
	return state.sector_levels[index] or 0
end

--- Тип следующей прокрутки: бесплатная, купленный токен (в любой когорте), иначе - по конфигу
---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@param paid_spins integer Купленных, еще не сыгранных прокруток
---@return string SPIN
function M.get_spin_type(state, config, paid_spins)
	if M.is_free_available(state) then
		return M.SPIN.FREE
	end
	if paid_spins > 0 then
		return M.SPIN.IAP
	end
	return config.extra_spin
end

--- Набор прокрутки
---@param config fun.lucky_wheel.config
---@param spin_type string SPIN
---@return fun.lucky_wheel.sector_config[]
function M.get_spin_sectors(config, spin_type)
	if spin_type == M.SPIN.FREE then
		return config.free_sectors
	end
	if spin_type == M.SPIN.IAP and config.iap_sectors then
		return config.iap_sectors
	end
	return config.extra_sectors
end

--- Сектора колеса в текущем состоянии: бесплатный набор или набор следующей прокрутки с ростом
---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@param paid_spins integer
---@param is_upgraded boolean|nil По умолчанию - текущее состояние
---@return fun.lucky_wheel.sector[]
function M.get_sectors(state, config, paid_spins, is_upgraded)
	if is_upgraded == nil then
		is_upgraded = M.is_upgraded(state)
	end
	local result = {}
	if not is_upgraded then
		for _, sector in ipairs(config.free_sectors) do
			table.insert(result, { token = sector.token, amount = sector.value, is_jackpot = sector.jackpot == true })
		end
		return result
	end
	local spin_type = paid_spins > 0 and M.SPIN.IAP or config.extra_spin
	for index, sector in ipairs(M.get_spin_sectors(config, spin_type)) do
		table.insert(result, {
			token = sector.token,
			amount = M.get_extra_value(sector, M.get_level(state, index)),
			is_jackpot = sector.jackpot == true,
		})
	end
	return result
end

--- Можно ли крутить этим типом. Бесплатная - только первая за сутки. Платная - на улучшенном колесе и при
--- купленном токене, в любой когорте. За видео - на улучшенном колесе, если конфиг дает видео
---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@param spin_type string SPIN
---@param paid_spins integer
---@return string|nil ERROR или nil - можно
function M.check_spin(state, config, spin_type, paid_spins)
	if not config.is_enabled then
		return M.ERROR.DISABLED
	end
	if M.get_spins_left(state, config) <= 0 then
		return M.ERROR.DONE
	end
	if spin_type == M.SPIN.FREE then
		if not M.is_free_available(state) then
			return M.ERROR.WRONG_TYPE
		end
		return nil
	end
	if not M.is_upgraded(state) then
		return M.ERROR.WRONG_TYPE
	end
	if spin_type == M.SPIN.IAP then
		if paid_spins <= 0 then
			return M.ERROR.NO_TOKEN
		end
		return nil
	end
	if spin_type == M.SPIN.REWARDED then
		if config.extra_spin ~= M.SPIN.REWARDED then
			return M.ERROR.WRONG_TYPE
		end
		return nil
	end
	return M.ERROR.WRONG_TYPE
end

--- Прокрутка: проверка, выбор сектора, награда, рост сектора, время джекпота (state меняется).
--- Награду не начисляет и токен не тратит - это делает вызывающий
---@param state fun.lucky_wheel.wheel_state
---@param config fun.lucky_wheel.config
---@param spin_type string SPIN
---@param paid_spins integer
---@param now number Секунды
---@param roll number Случайное число [0, 1)
---@param forced_sector integer|nil Выпадет этот сектор (читы, тесты)
---@return fun.lucky_wheel.result|nil result
---@return string|nil error ERROR
function M.spin(state, config, spin_type, paid_spins, now, roll, forced_sector)
	local error_code = M.check_spin(state, config, spin_type, paid_spins)
	if error_code then
		return nil, error_code
	end

	local sectors = M.get_spin_sectors(config, spin_type)
	local index = M.pick_sector(sectors, M.is_jackpot_blocked(state, config, now), roll)
	if forced_sector and sectors[forced_sector] then
		index = forced_sector
	end
	if not index then
		return nil, M.ERROR.NO_SECTOR
	end

	local is_free = spin_type == M.SPIN.FREE
	local sector = sectors[index]
	local amount = is_free and sector.value or M.get_extra_value(sector, M.get_level(state, index))
	state.spins_used = state.spins_used + 1
	if not is_free then
		state.sector_levels[index] = math.min(M.get_level(state, index) + 1, #sector.values - 1)
	end
	if sector.jackpot then
		state.jackpot_time = now
	end

	---@type fun.lucky_wheel.result
	return {
		sector = index,
		token = sector.token,
		amount = amount,
		is_jackpot = sector.jackpot == true,
		spin_type = spin_type,
		spin_number = state.spins_used,
	}
end

--- Конфиг для клиента: без весов (шансы игроку не показываем и не отдаем)
---@param config fun.lucky_wheel.config
---@return fun.lucky_wheel.config
function M.public_config(config)
	local function strip(sectors)
		if not sectors then
			return nil
		end
		local result = {}
		for index, sector in ipairs(sectors) do
			result[index] = { token = sector.token, value = sector.value, values = sector.values, jackpot = sector.jackpot }
		end
		return result
	end
	local result = {}
	for key, value in pairs(config) do
		result[key] = value
	end
	result.free_sectors = strip(config.free_sectors)
	result.extra_sectors = strip(config.extra_sectors)
	result.iap_sectors = strip(config.iap_sectors)
	return result
end

--- Дата YYYYMMDD по UTC со сдвигом границы суток (сервер). Арифметикой, без os.date: одинаково в любой песочнице
---@param now number Секунды UTC
---@param day_offset_sec number|nil Сдвиг границы суток (0 - полночь UTC)
---@return integer
function M.get_utc_day_code(now, day_offset_sec)
	-- Дни от 1970-01-01 -> гражданская дата (алгоритм days_from_civil Х. Хиннанта, обратный)
	local z = math.floor((now + (day_offset_sec or 0)) / 86400) + 719468
	local era = math.floor(z / 146097)
	local doe = z - era * 146097
	local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
	local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
	local mp = math.floor((5 * doy + 2) / 153)
	local day = doy - math.floor((153 * mp + 2) / 5) + 1
	local month = mp < 10 and mp + 3 or mp - 9
	local year = yoe + era * 400 + (month <= 2 and 1 or 0)
	return year * 10000 + month * 100 + day
end

--- Секунд до следующей границы суток по UTC
---@param now number
---@param day_offset_sec number|nil
---@return integer
function M.get_utc_seconds_to_reset(now, day_offset_sec)
	local shifted = math.floor(now + (day_offset_sec or 0))
	return 86400 - shifted % 86400
end

return M
