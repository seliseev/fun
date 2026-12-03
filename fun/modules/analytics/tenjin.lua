--- Провайдер аналитики Tenjin: события прогрессии уходят в Tenjin как пользовательские события.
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

--- Начало прогрессии: "<категория>_start" (для уровней - "level_start") со значением = номер уровня
---@param progression_category string
---@param level integer|string
function M:progression_start(progression_category, level)
    -- send_event_with_value принимает только целое; нечисловой уровень уходит без значения
    local value = tonumber(level)
    if value and value ~= math.floor(value) then
        value = nil
    end
    mmp.send_event(progression_category .. "_start", value)
end

return M
