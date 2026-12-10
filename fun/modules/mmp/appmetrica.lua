-- fun/modules/mmp/appmetrica.lua
--- MMP провайдер AppMetrica (глобальный модуль нативного расширения appmetrica, только Android)
--- Конфиг: "mmp": { "provider": "appmetrica", "appmetrica": { "api_key": "...", "report_yandex_ad_revenue": false } }
---
--- Доход Yandex Mobile Ads (ads provider "yandex_mobile") Ads SDK сам отправляет в AppMetrica
--- ("Синхронизация с Ads SDK" в кабинете), поэтому вручную его не шлём, иначе доход задвоится.
--- "report_yandex_ad_revenue": true - слать вручную (если синхронизация не используется).

local log = require("fun.libs.log")
local logger = log.get_logger("fun.mmp.appmetrica")

--- Параметры activate, которые берём из конфига как есть
local ACTIVATE_OPTIONS = {
    "logs",
    "session_timeout",
    "crash_reporting",
    "location_tracking",
    "data_sending_enabled",
    "user_profile_id",
}

--- Точность дохода AdMob (AdValue.PrecisionType) строкой для AppMetrica
local ADMOB_PRECISIONS = {
    [0] = "unknown",
    [1] = "estimated",
    [2] = "publisher_provided",
    [3] = "precise",
}

local runtime = {
    report_yandex_ad_revenue = false,
}

--- Таблица строк для payload (Map<String,String>): пустые значения пропускаем
---@param values table
---@return table|nil
local function string_payload(values)
    local payload = {}
    local is_empty = true
    for key, value in pairs(values) do
        if value ~= nil and value ~= "" then
            payload[key] = tostring(value)
            is_empty = false
        end
    end
    return not is_empty and payload or nil
end

---@param precision number|string|nil
---@return string|nil
local function precision_to_string(precision)
    if type(precision) == "number" then
        return ADMOB_PRECISIONS[precision] or tostring(precision)
    end
    return precision
end

---@class fun.mmp.provider.appmetrica: fun.mmp.provider
local M = {}

---@return boolean
function M.is_available()
    return appmetrica ~= nil
end

---@param config table
---@return boolean
function M.init(config)
    if not config.api_key or config.api_key == "" then
        logger:error("AppMetrica api_key not found in config")
        return false
    end

    local options = {}
    for _, key in ipairs(ACTIVATE_OPTIONS) do
        options[key] = config[key]
    end
    runtime.report_yandex_ad_revenue = config.report_yandex_ad_revenue == true

    appmetrica.activate(config.api_key, options)
    return true
end

--- Значение уходит в params (по умолчанию { value = value }): в AppMetrica у события нет числового значения
---@param name string
---@param value integer|nil
---@param params table|nil
function M.send_event(name, value, params)
    if not params and value ~= nil then
        params = { value = value }
    end
    appmetrica.report_event(name, params)
end

---@param purchase fun.mmp.purchase
function M.report_purchase(purchase)
    appmetrica.report_revenue({
        product_id = purchase.product_id,
        currency = purchase.currency,
        price_micros = math.floor(purchase.price * 1000000 + 0.5),
        quantity = purchase.quantity,
        receipt_data = purchase.original_json,
        receipt_signature = purchase.signature,
        payload = string_payload({ OrderID = purchase.transaction_id }),
    })
end

---@param ad_revenue fun.mmp.ad_revenue
function M.report_ad_revenue(ad_revenue)
    if ad_revenue.ads_provider == "yandex_mobile" and not runtime.report_yandex_ad_revenue then
        return
    end

    local ad_network = ad_revenue.ad_source_name
    if not ad_network or ad_network == "" then
        ad_network = ad_revenue.ads_provider
    end

    appmetrica.report_ad_revenue({
        amount = ad_revenue.value_micros / 1000000,
        currency = ad_revenue.currency,
        ad_type = ad_revenue.ad_type,
        ad_network = ad_network,
        ad_unit_id = ad_revenue.ad_unit_id,
        precision = precision_to_string(ad_revenue.precision),
        payload = string_payload({
            ads_provider = ad_revenue.ads_provider,
            response_id = ad_revenue.response_id,
            adapter = ad_revenue.adapter,
        }),
    })
end

function M.final() end

return M
