-- fun/modules/mmp/dummy.lua
--- Dummy MMP провайдер: ничего не отправляет, пишет события в лог (debug). Для разработки и платформ без MMP SDK
--- Конфиг: "mmp": { "provider": "dummy" }

local log = require("fun.libs.log")
local logger = log.get_logger("fun.mmp.dummy")

---@class fun.mmp.provider.dummy: fun.mmp.provider
local M = {}

---@return boolean
function M.is_available()
    return true
end

---@param config table
---@return boolean
function M.init(config)
    return true
end

---@param name string
---@param value integer|nil
---@param params table|nil
function M.send_event(name, value, params)
    logger:debug("Event", { name = name, value = value, params = params })
end

---@param purchase fun.mmp.purchase
function M.report_purchase(purchase)
    logger:debug("Purchase", purchase)
end

---@param ad_revenue fun.mmp.ad_revenue
function M.report_ad_revenue(ad_revenue)
    logger:debug("Ad revenue", ad_revenue)
end

function M.final() end

return M
