-- fun/modules/mmp/tenjin.lua
--- MMP провайдер Tenjin (глобальный модуль нативного расширения tenjin)
--- Конфиг: "mmp": { "provider": "tenjin", "tenjin": { "api_key": "...", "app_store": "other" } }

local log = require("fun.libs.log")
local logger = log.get_logger("fun.mmp.tenjin")

--- "app_store" в конфиге: googleplay (по умолчанию), amazon, other (RuStore и другие сторы)
local APP_STORES = {
    googleplay = "APP_STORE_GOOGLEPLAY",
    amazon = "APP_STORE_AMAZON",
    other = "APP_STORE_OTHER",
}

--- Сеть Tenjin для ILRD (event_ad_impression); nil - у провайдера рекламы нет сети в Tenjin, показ не отправляем
--- (Yandex Mobile Ads, Yandex Games, dummy)
---@param ads_provider string
---@return any|nil
local function ads_provider_to_tenjin_network(ads_provider)
    if ads_provider == "admob" then
        return tenjin.AD_NETWORK_ADMOB
    end
    return nil
end

---@class fun.mmp.provider.tenjin: fun.mmp.provider
local M = {}

---@return boolean
function M.is_available()
    return tenjin ~= nil
end

---@param config table
---@return boolean
function M.init(config)
    if not config.api_key then
        logger:error("Tenjin api_key not found in config")
        return false
    end

    tenjin.init(config.api_key)
    local app_store = APP_STORES[config.app_store or "googleplay"]
    if not app_store then
        logger:error("Unknown Tenjin app_store, using googleplay", { app_store = config.app_store })
        app_store = APP_STORES.googleplay
    end
    tenjin.set_app_store(tenjin[app_store])
    tenjin.connect()
    return true
end

---@param name string
---@param value integer|nil
---@param params table|nil Tenjin параметры событий не поддерживает
function M.send_event(name, value, params)
    if value then
        tenjin.send_event_with_value(name, value)
    else
        tenjin.send_event(name)
    end
end

--- Без чека Google Play (RuStore и т.п.) Tenjin получает покупку непроверенной
---@param purchase fun.mmp.purchase
function M.report_purchase(purchase)
    tenjin.transaction(purchase.product_id, purchase.currency, purchase.quantity, purchase.price, purchase.original_json, purchase.signature)
end

---@param ad_revenue fun.mmp.ad_revenue
function M.report_ad_revenue(ad_revenue)
    local network = ads_provider_to_tenjin_network(ad_revenue.ads_provider)
    if not network then
        return
    end

    local payload = json.encode({
        currency_code = ad_revenue.currency,
        value_micros = ad_revenue.value_micros,
        precision = ad_revenue.precision,
        ad_unit_id = ad_revenue.ad_unit_id,
        response_id = ad_revenue.response_id,
        mediation_adapter_class_name = ad_revenue.adapter,
        ad_source_name = ad_revenue.ad_source_name,
    })

    tenjin.event_ad_impression(network, payload)
end

function M.final() end

return M
