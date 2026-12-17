--- Колесо удачи на сервере Nakama (README «Lucky wheel», режим с сервером). Не модуль Defold: игра копирует
--- fun/lucky_wheel/core.lua и этот файл в модули Nakama - с той же структурой папок
--- (modules/fun/lucky_wheel/*.lua -> require("fun.lucky_wheel.*")) или в одну папку под плоскими именами
--- fun_lucky_wheel_core.lua и fun_lucky_wheel_nakama.lua (выкладка без подпапок) - и в main.lua вызывает register.
---
--- Сервер - источник правды: выбирает сектор, считает сутки по UTC, хранит состояние игрока
--- (Storage, пишет только сервер), начисляет награду и тратит купленный токен в кошельке Nakama. Ключ кошелька =
--- id токена на клиенте (chips -> chips), поэтому клиентское зеркало кошелька обновляется без кода игры.
--- Состояние, награда и токен меняются одной транзакцией (nk.multi_update), параллельные прокрутки
--- отсекает версия записи.
---
--- RPC (<prefix> по умолчанию "lucky_wheel"):
---   <prefix>_state {}                        -> { config, state, reset_in, wallet }
---   <prefix>_spin  { spin_type, sector? }    -> { result, config, state, reset_in, wallet }
---   <prefix>_reset {}                        -> как _state; только при is_dev (читы, тесты)
--- Ошибка прокрутки - FAILED_PRECONDITION с текстом core.ERROR (done, wrong_type, no_token, disabled, no_sector).

local nk = require("nakama")
-- Структура папок FUN или плоские имена (выкладка без подпапок)
local has_core, core = pcall(require, "fun.lucky_wheel.core")
if not has_core then
	core = require("fun_lucky_wheel_core")
end

local M = {}

local CODE = { INVALID_ARGUMENT = 3, PERMISSION_DENIED = 7, FAILED_PRECONDITION = 9, ABORTED = 10 }
--- Попыток записи при конфликте версии (параллельные прокрутки одного игрока)
local WRITE_ATTEMPTS = 3

---@class fun.lucky_wheel.nakama.options
---@field config fun.lucky_wheel.config|fun(context: table, user_id: string): fun.lucky_wheel.config Конфиг с весами
---@field rpc_prefix string|nil По умолчанию "lucky_wheel"
---@field collection string|nil Storage, по умолчанию "fun"
---@field key string|nil По умолчанию "lucky_wheel"
---@field spin_token string|nil Токен купленной прокрутки в кошельке, по умолчанию "wheel_spin"
---@field day_offset_sec number|nil Граница суток: 0 - полночь UTC
---@field is_dev boolean|fun(context: table): boolean Принимать sector (подкрутка) и _reset
---@field on_spin fun(context: table, user_id: string, result: fun.lucky_wheel.result)|nil После начисления (аналитика)

local function fail(message, code)
	error({ message, code })
end

local function decode(payload)
	if not payload or payload == "" then
		return {}
	end
	local ok, data = pcall(nk.json_decode, payload)
	if not ok or type(data) ~= "table" then
		fail("bad json", CODE.INVALID_ARGUMENT)
	end
	return data
end

local function now_sec()
	return nk.time() / 1000
end

local function require_user(context)
	if not context.user_id then
		fail("user only", CODE.PERMISSION_DENIED)
	end
	return context.user_id
end

---@return table<string, integer>
local function read_wallet(user_id)
	local wallet = nk.account_get_id(user_id).wallet
	if type(wallet) == "string" then
		wallet = nk.json_decode(wallet)
	end
	return wallet or {}
end

--- Регистрирует RPC колеса
---@param options fun.lucky_wheel.nakama.options
function M.register(options)
	local prefix = options.rpc_prefix or "lucky_wheel"
	local collection = options.collection or "fun"
	local key = options.key or "lucky_wheel"
	local spin_token = options.spin_token or "wheel_spin"
	local is_seeded = false

	local function get_config(context, user_id)
		if type(options.config) == "function" then
			return options.config(context, user_id)
		end
		return options.config
	end

	local function is_dev(context)
		if type(options.is_dev) == "function" then
			return options.is_dev(context) == true
		end
		return options.is_dev == true
	end

	--- Состояние игрока с версией записи; сутки уже проверены (сброс не записан - запишет прокрутка)
	local function read_state(user_id, config, now)
		local object = nk.storage_read({ { collection = collection, key = key, user_id = user_id } })[1]
		local state = core.new_state()
		if object and type(object.value) == "table" then
			for field, value in pairs(object.value) do
				state[field] = value
			end
		end
		core.check_day(state, config, core.get_utc_day_code(now, options.day_offset_sec))
		return state, object and object.version or "*"
	end

	local function write_op(user_id, state, version)
		return { collection = collection, key = key, user_id = user_id, value = state, version = version,
			permission_read = 1, permission_write = 0 }
	end

	local function response(config, state, now, wallet, result)
		return nk.json_encode({
			result = result,
			config = core.public_config(config),
			state = state,
			reset_in = core.get_utc_seconds_to_reset(now, options.day_offset_sec),
			wallet = wallet,
		})
	end

	local function rpc_state(context, payload)
		local user_id = require_user(context)
		local now = now_sec()
		local config = get_config(context, user_id)
		local state = read_state(user_id, config, now)
		return response(config, state, now, read_wallet(user_id))
	end

	local function rpc_spin(context, payload)
		local user_id = require_user(context)
		local request = decode(payload)
		local spin_type = tostring(request.spin_type or "")
		local forced = is_dev(context) and tonumber(request.sector) or nil
		if not is_seeded then
			math.randomseed(nk.time())
			is_seeded = true
		end

		local config = get_config(context, user_id)
		for attempt = 1, WRITE_ATTEMPTS do
			local now = now_sec()
			local state, version = read_state(user_id, config, now)
			local wallet = read_wallet(user_id)
			local result, error_code = core.spin(state, config, spin_type, wallet[spin_token] or 0, now, math.random(), forced)
			if not result then
				fail(error_code, CODE.FAILED_PRECONDITION)
			end

			local changeset = { [result.token] = result.amount }
			if spin_type == core.SPIN.IAP then
				changeset[spin_token] = (changeset[spin_token] or 0) - 1
			end
			local metadata = { reason = prefix, spin_type = spin_type, sector = result.sector, day = state.day }
			local ok = pcall(nk.multi_update, {}, { write_op(user_id, state, version) }, {},
				{ { user_id = user_id, changeset = changeset, metadata = metadata } }, true)
			if ok then
				if options.on_spin then
					options.on_spin(context, user_id, result)
				end
				return response(config, state, now, read_wallet(user_id), result)
			end
			-- Конфликт версии (параллельная прокрутка) или токен ушел в минус: перечитываем и проверяем заново
			nk.logger_warn(string.format("%s_spin: write failed, attempt %d", prefix, attempt))
		end
		fail("busy", CODE.ABORTED)
	end

	local function rpc_reset(context, payload)
		local user_id = require_user(context)
		if not is_dev(context) then
			fail("dev only", CODE.PERMISSION_DENIED)
		end
		local now = now_sec()
		local config = get_config(context, user_id)
		local state = core.new_state()
		core.reset_day(state, config, core.get_utc_day_code(now, options.day_offset_sec))
		nk.storage_write({ write_op(user_id, state, nil) })
		return response(config, state, now, read_wallet(user_id))
	end

	nk.register_rpc(rpc_state, prefix .. "_state")
	nk.register_rpc(rpc_spin, prefix .. "_spin")
	nk.register_rpc(rpc_reset, prefix .. "_reset")
end

return M
