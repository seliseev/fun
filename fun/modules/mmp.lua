local iap_events = require("fun.modules.iap.events")
local iap_service = require("fun.modules.iapservice")
local ads = require("fun.modules.ads.ads")
local ads_events = require("fun.modules.ads.events")
local ads_service = require("fun.modules.adsservice")
local target = require("fun.modules.target")

local log = require("fun.libs.log")
local logger = log.get_logger("fun.mmp")

--- @class fun.mmp
local M = {
    runtime = {
        is_available = false,
        is_initialized = false,
    }
}

--- Сеть Tenjin для ILRD (event_ad_impression); nil - у провайдера нет сети в Tenjin, показ не отправляем
--- (Yandex Mobile Ads, Yandex Games, dummy)
local function provider_name_to_tenjin_name(provider_name)
    if provider_name == ads.PROVIDERS.ADMOB then
        return tenjin.AD_NETWORK_ADMOB
    end
    return nil
end

--- "app_store" в target: googleplay (по умолчанию), amazon, other (RuStore и другие сторы)
local APP_STORES = {
    googleplay = "APP_STORE_GOOGLEPLAY",
    amazon = "APP_STORE_AMAZON",
    other = "APP_STORE_OTHER",
}


local function on_ad_paid(currency_code, value_micros, precision, ad_unit_id, response_id, mediation_adapter_class_name, ad_source_name)

    local provider_name = ads_service.get_current_provider()
    if not provider_name then
        logger:error("Ads provider not initialized")
        return
    end

    local network = provider_name_to_tenjin_name(provider_name)
    if not network then
        return
    end

    local payload = json.encode({
        currency_code = currency_code,
        value_micros = value_micros,
        precision = precision,
        ad_unit_id = ad_unit_id,
        response_id = response_id,
        mediation_adapter_class_name = mediation_adapter_class_name,
        ad_source_name = ad_source_name,
    })

    tenjin.event_ad_impression(network, payload)
end

--- Обработка события завершения покупки
---@param transaction fun.iap.transaction
---@param error table|nil
local function on_purchase_purchased(transaction, error)

    local sku = iap_service.get_sku_for_product_id(transaction.product_id)
    if not sku then
        logger:error("SKU not found", {product_id = transaction.product_id})
        return
    end

    local lot = iap_service.get_lot(sku)
    if not lot then
        logger:error("Lot not found", {sku = sku})
        return
    end

    -- Без чека Google Play (RuStore и т.п.) Tenjin получает покупку непроверенной
    tenjin.transaction(transaction.product_id, lot.product.currency_code, 1, lot.product.price, transaction.original_json, transaction.signature)

end


--- Отправляет пользовательское событие в Tenjin (до инициализации и без SDK - ничего не делает)
---@param name string Имя события
---@param value integer|nil Целое значение события
function M.send_event(name, value)
    if not M.runtime.is_initialized then
        return
    end

    if value then
        tenjin.send_event_with_value(name, value)
    else
        tenjin.send_event(name)
    end
end


function M.fun_pre_init()
    M.runtime.is_available = tenjin ~= nil
    if not M.runtime.is_available then
        logger:warn("Tenjin not available")
        return
    end

    logger:info("Tenjin available")
end

function M.fun_init()
    if not M.runtime.is_available then
        return
    end

    local config = target.get_module_parameter("mmp", "tenjin")
    if not config then
        logger:error("Tenjin config not found")
        return
    end

    tenjin.init(config.api_key)
	local app_store = APP_STORES[config.app_store or "googleplay"]
	if not app_store then
		logger:error("Unknown Tenjin app_store, using googleplay", { app_store = config.app_store })
		app_store = APP_STORES.googleplay
	end
	tenjin.set_app_store(tenjin[app_store])
	tenjin.connect()
	M.runtime.is_initialized = true

    iap_events.on_purchase_purchased:subscribe(on_purchase_purchased)
    ads_events.on_interstitial_paid:subscribe(on_ad_paid)
    ads_events.on_rewarded_paid:subscribe(on_ad_paid)
    ads_events.on_banner_paid:subscribe(on_ad_paid)
end

function M.fun_post_init()

end

function M.fun_update(dt)

end

function M.fun_on_message(message_id, message, sender)

end

function M.fun_final()
    if not M.runtime.is_available then
        return
    end

    iap_events.on_purchase_purchased:unsubscribe(on_purchase_purchased)
    ads_events.on_interstitial_paid:unsubscribe(on_ad_paid)
    ads_events.on_rewarded_paid:unsubscribe(on_ad_paid)
    ads_events.on_banner_paid:unsubscribe(on_ad_paid)
end

return M