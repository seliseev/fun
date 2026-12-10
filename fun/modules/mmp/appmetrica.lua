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

--- Расширение принимает в строковых полях только строки: числа и т.п. приводим, nil оставляем
---@param value any
---@return string|nil
local function to_string(value)
    if value == nil then
        return nil
    end
    return tostring(value)
end

---@param currency any
---@return string|nil
local function currency_code(currency)
    local code = to_string(currency)
    return code and string.upper(code)
end

---@param precision number|string|nil
---@return string|nil
local function precision_to_string(precision)
    if type(precision) == "number" then
        return ADMOB_PRECISIONS[precision] or tostring(precision)
    end
    return to_string(precision)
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

    -- defold-appmetrica 1.0.1+: false - активация не удалась (ошибка SDK в logcat); 1.0.0 ничего не возвращает
    local result = appmetrica.activate(config.api_key, options)
    if result == false then
        logger:error("AppMetrica activation failed, see logcat")
        return false
    end

    if not runtime.report_yandex_ad_revenue then
        logger:info("Yandex Mobile Ads revenue is not sent by FUN: Ads SDK reports it to AppMetrica itself (\"Sync with Ads SDK\" in the console). Set \"report_yandex_ad_revenue\": true to send it manually")
    end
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
        product_id = to_string(purchase.product_id),
        currency = currency_code(purchase.currency),
        price_micros = math.floor(purchase.price * 1000000 + 0.5),
        quantity = purchase.quantity,
        receipt_data = to_string(purchase.original_json),
        receipt_signature = to_string(purchase.signature),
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
        currency = currency_code(ad_revenue.currency),
        ad_type = ad_revenue.ad_type,
        ad_network = to_string(ad_network),
        ad_unit_id = to_string(ad_revenue.ad_unit_id),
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
