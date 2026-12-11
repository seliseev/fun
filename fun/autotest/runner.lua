--- Runner тестового режима
--- Последовательно запускает сценарии в корутинах, печатает результат строками "AUTOTEST ..."
--- и завершает игру: код 0, если все сценарии прошли, иначе 1.
--- Запуск - из скрипта в коллекции игры, когда [autotest] enabled = 1: runner.run(scenarios, runner.get_filter()).
--- Сборка и запуск снаружи - инструмент FUN test/run (tools/test/README.md)

local log = require("fun.libs.log")
local fun_sound = require("fun.modules.sound")

local logger = log.get_logger("autotest")

local DEFAULT_TIMEOUT = 30

---@class fun.autotest.scenario
---@field name string
---@field timeout number|nil Секунды на весь сценарий, по умолчанию 30
---@field slow boolean|nil Долгий сценарий (полный прогон): без фильтра не запускается, только по имени или с all
---@field run fun(t: fun.autotest.context)

---@class fun.autotest.context
---@field wait fun(seconds: number) Ждать указанное время (игра продолжает работать)
---@field wait_until fun(condition: fun(): boolean, timeout: number|nil, message: string|nil) Ждать, пока условие не станет истинным

---@class fun.autotest.run_state
---@field scenario fun.autotest.scenario
---@field co thread
---@field is_finished boolean
---@field started_at number
---@field timeout_handle hash
---@field on_done fun(is_passed: boolean)

---@class fun.autotest.runner
local M = {}

---@type fun.autotest.run_state|nil Сценарий, который выполняется сейчас
local current = nil

local function report(line)
	-- print, а не logger: строки должны попасть в вывод при любом уровне логов
	print("AUTOTEST " .. line)
end

---@param state fun.autotest.run_state
---@param is_passed boolean
---@param error_message string|nil
local function finish(state, is_passed, error_message)
	if state.is_finished then
		return
	end
	state.is_finished = true
	timer.cancel(state.timeout_handle)

	local duration = string.format("%.2fs", socket.gettime() - state.started_at)
	if is_passed then
		report("PASS " .. state.scenario.name .. " " .. duration)
	else
		report("FAIL " .. state.scenario.name .. " " .. duration .. ": " .. tostring(error_message))
	end
	state.on_done(is_passed)
end

--- Продолжить корутину сценария
---@param state fun.autotest.run_state
local function resume(state)
	if state.is_finished then
		return
	end
	local ok, error_message = coroutine.resume(state.co)
	if not ok then
		finish(state, false, debug.traceback(state.co, error_message))
	elseif coroutine.status(state.co) == "dead" then
		finish(state, true)
	end
end

---@type fun.autotest.context
local context = {
	wait = function(seconds)
		local state = current
		assert(state and coroutine.running() == state.co, "t.wait is allowed only inside a scenario")
		timer.delay(seconds, false, function()
			resume(state)
		end)
		coroutine.yield()
	end,
}

context.wait_until = function(condition, timeout, message)
	local deadline = socket.gettime() + (timeout or 5)
	while not condition() do
		if socket.gettime() > deadline then
			error((message or "condition") .. ": timeout", 2)
		end
		context.wait(0)
	end
end

--- Отбирает сценарии по фильтру
---@param scenarios fun.autotest.scenario[]
---@param filter string Имена через запятую; пустая строка - быстрые (без slow), "all" - все
---@return fun.autotest.scenario[] selected, string[] unknown_names
local function select_scenarios(scenarios, filter)
	if filter == "all" then
		return scenarios, {}
	end
	if filter == "" then
		local fast = {}
		for _, scenario in ipairs(scenarios) do
			if not scenario.slow then
				table.insert(fast, scenario)
			end
		end
		return fast, {}
	end

	local by_name = {}
	for _, scenario in ipairs(scenarios) do
		by_name[scenario.name] = scenario
	end

	local selected, unknown = {}, {}
	for name in filter:gmatch("[^,%s]+") do
		if by_name[name] then
			table.insert(selected, by_name[name])
		else
			table.insert(unknown, name)
		end
	end
	return selected, unknown
end

--- Запускает один сценарий
---@param scenario fun.autotest.scenario
---@param on_done fun(is_passed: boolean)
local function run_scenario(scenario, on_done)
	---@type fun.autotest.run_state
	local state = {
		scenario = scenario,
		is_finished = false,
		started_at = socket.gettime(),
		on_done = on_done,
		co = coroutine.create(function()
			scenario.run(context)
		end),
	}
	current = state

	-- Ошибки Lua в других скриптах во время сценария тоже валят сценарий
	sys.set_error_handler(function(source, message, traceback)
		finish(state, false, "script error (" .. tostring(source) .. "): " .. tostring(message) .. "\n" .. tostring(traceback))
	end)

	state.timeout_handle = timer.delay(scenario.timeout or DEFAULT_TIMEOUT, false, function()
		finish(state, false, "timeout")
	end)

	report("RUN " .. scenario.name)
	resume(state)
end

---@class fun.autotest.progress
---@field selected fun.autotest.scenario[]
---@field index integer
---@field passed integer
---@field failed integer

---@param progress fun.autotest.progress
local function next_scenario(progress)
	progress.index = progress.index + 1
	local scenario = progress.selected[progress.index]
	if not scenario then
		report("SUMMARY passed=" .. progress.passed .. " failed=" .. progress.failed)
		sys.exit((progress.failed > 0 or progress.passed == 0) and 1 or 0)
		return
	end

	run_scenario(scenario, function(is_passed)
		if is_passed then
			progress.passed = progress.passed + 1
		else
			progress.failed = progress.failed + 1
		end
		-- Следующий сценарий с нового кадра, чтобы не продолжать внутри корутины предыдущего
		timer.delay(0, false, function()
			next_scenario(progress)
		end)
	end)
end

--- Включен ли тестовый режим ([autotest] enabled = 1)
---@return boolean
function M.is_enabled()
	return sys.get_config_int("autotest.enabled", 0) == 1
end

--- Фильтр сценариев из настройки autotest.scenario (test/run передает его движку --config)
---@return string
function M.get_filter()
	return sys.get_config_string("autotest.scenario", "")
end

--- Запустить сценарии и завершить игру
---@param scenarios fun.autotest.scenario[]
---@param filter string Имена сценариев через запятую; пустая строка - быстрые, "all" - все
function M.run(scenarios, filter)
	-- Реально звук глушит [sound] gain = 0 (test/run ставит его всегда): группа master в Defold не общая шина,
	-- на группы игры (music, sound) set_muted не влияет. Настройки звука в сейве не трогаем
	fun_sound.set_muted("autotest", true)
	local selected, unknown = select_scenarios(scenarios, filter)
	---@type fun.autotest.progress
	local progress = { selected = selected, index = 0, passed = 0, failed = 0 }

	for _, name in ipairs(unknown) do
		report("FAIL " .. name .. ": unknown scenario")
		progress.failed = progress.failed + 1
	end

	logger:info("Autotest started", { scenarios = #selected, filter = filter })
	next_scenario(progress)
end

return M
