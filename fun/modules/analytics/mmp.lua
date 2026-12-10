--- Провайдер аналитики MMP: старт и завершение прогрессии уходят пользовательскими событиями в текущий MMP
--- (fun.modules.mmp: Tenjin, AppMetrica, ...). SDK запускает модуль mmp (провайдер и ключ - в target "mmp"),
--- этот провайдер только отправляет события через него; без настроенного mmp события никуда не уходят.
--- Включается ключом "mmp" в target "analytics" ("tenjin" - прежнее имя, работает так же).

local base_provider = require("fun.modules.analytics.base_provider")
local mmp = require("fun.modules.mmp")

---@class fun.analytics.mmp: fun.analytics.base_provider
local M = {}
setmetatable(M, { __index = base_provider })

--- Инициализация провайдера. MMP SDK запускает модуль mmp (он инициализируется после analytics)
---@param config table|nil Конфигурация провайдера
function M:init(config)
end

--- Номер уровня как значение события: Tenjin принимает только целое, иначе nil (событие без значения)
---@param level integer|string
---@return integer|nil
local function level_value(level)
    local value = tonumber(level)
    if value and value == math.floor(value) then
        return value
    end
    return nil
end

--- Событие прогрессии: Tenjin - значение = номер уровня, AppMetrica - параметр level
---@param name string
---@param level integer|string
local function send_progression_event(name, level)
    mmp.send_event(name, level_value(level), { level = level })
end

--- Начало прогрессии: "<категория>_start" (для уровней - "level_start") с номером уровня
---@param progression_category string
---@param level integer|string
function M:progression_start(progression_category, level)
    send_progression_event(progression_category .. "_start", level)
end

--- Завершение прогрессии: "<категория>_complete" (для уровней - "level_complete") с номером уровня
---@param progression_category string
---@param level integer|string
---@param score number|nil
function M:progression_complete(progression_category, level, score)
    send_progression_event(progression_category .. "_complete", level)
end

return M
