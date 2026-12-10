--- Провайдер аналитики Tenjin: старт и завершение прогрессии уходят в Tenjin как пользовательские события.
--- SDK инициализирует модуль mmp (ключ и стор - в target "mmp"), провайдер только отправляет события через него.
--- Включается ключом "tenjin" в target "analytics".

local log = require("fun.libs.log")
local base_provider = require("fun.modules.analytics.base_provider")
local mmp = require("fun.modules.mmp")

local logger = log.get_logger("fun.analytics.tenjin")

---@class fun.analytics.tenjin: fun.analytics.base_provider
local M = {}
setmetatable(M, { __index = base_provider })

--- Инициализация провайдера
---@param config table|nil Конфигурация провайдера
function M:init(config)
    if not tenjin then
        logger:warn("tenjin extension is not available at this platform")
    end
end

--- Номер уровня как значение события: send_event_with_value принимает только целое, иначе nil (событие без значения)
---@param level integer|string
---@return integer|nil
local function level_value(level)
    local value = tonumber(level)
    if value and value == math.floor(value) then
        return value
    end
    return nil
end

--- Начало прогрессии: "<категория>_start" (для уровней - "level_start") со значением = номер уровня
---@param progression_category string
---@param level integer|string
function M:progression_start(progression_category, level)
    mmp.send_event(progression_category .. "_start", level_value(level))
end

--- Завершение прогрессии: "<категория>_complete" (для уровней - "level_complete") со значением = номер уровня
---@param progression_category string
---@param level integer|string
---@param score number|nil
function M:progression_complete(progression_category, level, score)
    mmp.send_event(progression_category .. "_complete", level_value(level))
end

return M
