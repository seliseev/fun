--- FUN Module: mmp
--- Фасад MMP (атрибуция и доход: Tenjin, AppMetrica, ...). Провайдер выбирается в target:
---     "mmp": { "provider": "appmetrica", "appmetrica": { "api_key": "..." } }
--- Без "provider", но с ключом "tenjin" - провайдер tenjin (старые конфиги).
--- Фасад сам подписывается на покупки (iap_events.on_purchase_purchased) и доход с рекламы (ads_events.on_*_paid)
--- и передаёт провайдеру нормализованные данные (fun.mmp.purchase, fun.mmp.ad_revenue, см. mmp/interface.lua).
--- Нет SDK провайдера на платформе (редактор, web, iOS) - модуль выключен, все вызовы ничего не делают.

local iap_events = require("fun.modules.iap.events")
local iap_service = require("fun.modules.iapservice")
local ads_events = require("fun.modules.ads.events")
local ads_service = require("fun.modules.adsservice")
local target = require("fun.modules.target")

local log = require("fun.libs.log")
local logger = log.get_logger("fun.mmp")

--- @class fun.mmp
local M = {
    --- @enum fun.mmp.providers
    PROVIDERS = {
        TENJIN = "tenjin",
        APPMETRICA = "appmetrica",
        DUMMY = "dummy",
    },

    runtime = {
        --- @type string|nil Имя текущего провайдера, nil - MMP не настроен или SDK нет
        provider_name = nil,
        --- @type fun.mmp.provider|nil
        provider = nil,
        --- SDK провайдера есть на платформе (проверяется в fun_init)
        is_available = false,
        is_initialized = false,
    }
}

local provider_list = nil
---@return table<string, fun.mmp.provider>
local function get_provider_list()
    if not provider_list then
        provider_list = {
            [M.PROVIDERS.TENJIN] = require("fun.modules.mmp.tenjin"),
            [M.PROVIDERS.APPMETRICA] = require("fun.modules.mmp.appmetrica"),
            [M.PROVIDERS.DUMMY] = require("fun.modules.mmp.dummy"),
        }
    end
    return provider_list
end

--- Вызывает метод провайдера; ошибка SDK (неверные аргументы и т.п.) пишется в лог, игру не роняет
---@param method_name string
local function call_provider(method_name, ...)
    if not M.runtime.is_initialized then
        return
    end

    -- Аргументы могут содержать nil (send_event(name, nil, params)): длину берём из select, а не из таблицы
    local args_count = select("#", ...)
    local args = { ... }
    local ok, error = pcall(function()
        M.runtime.provider[method_name](unpack(args, 1, args_count))
    end)
    if not ok then
        logger:error("Error calling MMP provider", { provider = M.runtime.provider_name, method = method_name, error = error })
    end
end

--- Имя провайдера из конфига: "provider", иначе ключ "tenjin" (конфиги до появления провайдеров)
---@param config table
---@return string|nil
local function resolve_provider_name(config)
    if config.provider then
        return config.provider
    end
    if config[M.PROVIDERS.TENJIN] then
        return M.PROVIDERS.TENJIN
    end
    return nil
end

--- Обработка события завершения покупки
---@param transaction fun.iap.transaction
---@param error table|nil
local function on_purchase_purchased(transaction, error)
    local sku = iap_service.get_sku_for_product_id(transaction.product_id)
    if not sku then
        logger:error("SKU not found", { product_id = transaction.product_id })
        return
    end

    local lot = iap_service.get_lot(sku)
    if not lot or not lot.product then
        logger:error("Lot or its product not found", { sku = sku })
        return
    end

    ---@type fun.mmp.purchase
    local purchase = {
        product_id = transaction.product_id,
        currency = lot.product.currency_code,
        price = lot.product.price,
        quantity = 1,
        original_json = transaction.original_json,
        signature = transaction.signature,
        transaction_id = transaction.transaction_id,
    }
    call_provider("report_purchase", purchase)
end

--- Обработчик ads_events.on_*_paid для типа рекламы ad_type
---@param ad_type "interstitial"|"rewarded"|"banner"
---@return fun(currency_code: string, value_micros: number, precision: number|string, ad_unit_id: string, response_id: string, mediation_adapter_class_name: string, ad_source_name: string)
local function create_ad_paid_handler(ad_type)
    return function(currency_code, value_micros, precision, ad_unit_id, response_id, mediation_adapter_class_name, ad_source_name)
        local ads_provider = ads_service.get_current_provider()
        if not ads_provider then
            logger:error("Ads provider not initialized")
            return
        end

        ---@type fun.mmp.ad_revenue
        local ad_revenue = {
            ads_provider = ads_provider,
            ad_type = ad_type,
            currency = currency_code,
            value_micros = value_micros,
            precision = precision,
            ad_unit_id = ad_unit_id,
            response_id = response_id,
            adapter = mediation_adapter_class_name,
            ad_source_name = ad_source_name,
        }
        call_provider("report_ad_revenue", ad_revenue)
    end
end

local on_interstitial_paid = create_ad_paid_handler("interstitial")
local on_rewarded_paid = create_ad_paid_handler("rewarded")
local on_banner_paid = create_ad_paid_handler("banner")


--- Запущен ли MMP провайдер (настроен в target и SDK есть на платформе)
---@return boolean
function M.is_initialized()
    return M.runtime.is_initialized
end

--- Имя текущего провайдера (fun.mmp.providers), nil - MMP не запущен
---@return string|nil
function M.get_provider_name()
    if not M.runtime.is_initialized then
        return nil
    end
    return M.runtime.provider_name
end

--- Отправляет пользовательское событие в MMP (до инициализации и без SDK - ничего не делает)
--- Tenjin: событие name со значением value. AppMetrica: событие name с params (без params - { value = value }).
---@param name string Имя события
---@param value integer|nil Целое значение события
---@param params table|nil Параметры события для провайдеров, которые их поддерживают (AppMetrica)
function M.send_event(name, value, params)
    call_provider("send_event", name, value, params)
end


function M.fun_pre_init()

end

function M.fun_init()
    if not target.has_module("mmp") then
        logger:info("MMP is not configured in target")
        return
    end

    local config = target.get_module_config("mmp") or {}
    local provider_name = resolve_provider_name(config)
    if not provider_name then
        logger:error("\"mmp\": { \"provider\": \"...\" } is missing in target configuration file")
        return
    end

    local provider = get_provider_list()[provider_name]
    if not provider then
        logger:error("MMP provider not found", { provider = provider_name })
        return
    end

    M.runtime.is_available = provider.is_available()
    if not M.runtime.is_available then
        logger:warn("MMP provider SDK is not available at this platform", { provider = provider_name })
        return
    end

    local ok, result = pcall(provider.init, config[provider_name] or {})
    if not ok or not result then
        logger:error("Error initializing MMP provider", { provider = provider_name, error = not ok and result or nil })
        return
    end

    M.runtime.provider_name = provider_name
    M.runtime.provider = provider
    M.runtime.is_initialized = true

    iap_events.on_purchase_purchased:subscribe(on_purchase_purchased)
    ads_events.on_interstitial_paid:subscribe(on_interstitial_paid)
    ads_events.on_rewarded_paid:subscribe(on_rewarded_paid)
    ads_events.on_banner_paid:subscribe(on_banner_paid)

    logger:info("MMP initialized. Current provider: \"" .. provider_name .. "\"")
end

function M.fun_post_init()

end

function M.fun_update(dt)

end

function M.fun_on_message(message_id, message, sender)

end

function M.fun_final()
    if not M.runtime.is_initialized then
        return
    end

    iap_events.on_purchase_purchased:unsubscribe(on_purchase_purchased)
    ads_events.on_interstitial_paid:unsubscribe(on_interstitial_paid)
    ads_events.on_rewarded_paid:unsubscribe(on_rewarded_paid)
    ads_events.on_banner_paid:unsubscribe(on_banner_paid)

    call_provider("final")
    M.runtime.is_initialized = false
end

return M
