--- Мини-раннер unit-тестов (без внешних зависимостей, без инициализации FUN)
--- Точка входа - скрипт bootstrap-коллекции unit-сборки: sys.exit(t.run({ require("tests.unit.x_test"), ... }) > 0 and 1 or 0)
--- Файл тестов возвращает function(t), внутри - t.describe / t.test и проверки t.equal, t.is_true, ...
--- Результат печатается строками "UNIT ...": UNIT FAIL <группа> / <тест>: <ошибка> и UNIT SUMMARY passed=N failed=M

---@class fun.autotest.unit
local M = {}

local cases = {}
local current_group = ""

local function fail(message, default_message)
	-- level 3: место вызова проверки в тесте
	error(message and (message .. ": " .. default_message) or default_message, 3)
end

local function deep_equal(a, b)
	if a == b then
		return true
	end
	if type(a) ~= "table" or type(b) ~= "table" then
		return false
	end
	for k, v in pairs(a) do
		if not deep_equal(v, b[k]) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

local function dump(value)
	if type(value) ~= "table" then
		return type(value) == "string" and ("\"" .. value .. "\"") or tostring(value)
	end
	local parts = {}
	for k, v in pairs(value) do
		table.insert(parts, tostring(k) .. "=" .. dump(v))
	end
	table.sort(parts)
	return "{" .. table.concat(parts, ", ") .. "}"
end

---@param name string
---@param fn fun()
function M.describe(name, fn)
	local previous = current_group
	current_group = previous == "" and name or (previous .. " / " .. name)
	fn()
	current_group = previous
end

---@param name string
---@param fn fun()
function M.test(name, fn)
	table.insert(cases, { name = current_group .. " / " .. name, fn = fn })
end

function M.equal(actual, expected, message)
	if actual ~= expected then
		fail(message, "expected " .. dump(expected) .. ", got " .. dump(actual))
	end
end

--- Сравнение таблиц по содержимому
function M.same(actual, expected, message)
	if not deep_equal(actual, expected) then
		fail(message, "expected " .. dump(expected) .. ", got " .. dump(actual))
	end
end

function M.is_true(value, message)
	if not value then
		fail(message, "expected truthy value, got " .. dump(value))
	end
end

function M.is_false(value, message)
	if value then
		fail(message, "expected falsy value, got " .. dump(value))
	end
end

function M.is_nil(value, message)
	if value ~= nil then
		fail(message, "expected nil, got " .. dump(value))
	end
end

function M.not_nil(value, message)
	if value == nil then
		fail(message, "expected not nil")
	end
end

--- Список должен быть пустым; иначе печатаются первые элементы (удобно для проверок данных)
---@param list table
---@param message string|nil
function M.empty(list, message)
	if #list > 0 then
		local shown = {}
		for i = 1, math.min(#list, 10) do
			shown[i] = tostring(list[i])
		end
		fail(message, #list .. " problem(s): " .. table.concat(shown, "; ") .. (#list > 10 and "; ..." or ""))
	end
end

--- Сортированный список (для сравнения наборов без учета порядка)
---@param list table
---@return table
function M.sorted(list)
	local copy = {}
	for i, v in ipairs(list) do
		copy[i] = v
	end
	table.sort(copy)
	return copy
end

--- Запустить все зарегистрированные тесты
---@param suites (fun(t: fun.autotest.unit))[]
---@return integer failed
function M.run(suites)
	for _, suite in ipairs(suites) do
		suite(M)
	end

	local passed, failed = 0, 0
	for _, case in ipairs(cases) do
		local ok, err = xpcall(case.fn, debug.traceback)
		if ok then
			passed = passed + 1
		else
			failed = failed + 1
			print("UNIT FAIL " .. case.name .. ": " .. tostring(err))
		end
	end
	print("UNIT SUMMARY passed=" .. passed .. " failed=" .. failed)
	return failed
end

return M
