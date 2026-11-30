-- fun/modules/ads/yandexmobile.lua
--- Ads provider for Yandex Mobile Ads (Android/iOS apps: RuStore and other stores where AdMob doesn't serve).
---
--- Extension: https://github.com/osov/defold-yandex-easy-monetization (global `yandexads`, Yandex Mobile Ads SDK
--- with mediation: myTarget/VK Ads, Google, Unity Ads, AppLovin, IronSource, Mintegral, BigoAds, Vungle).
--- Unit ids are "R-M-<app>-<block>" from the Yandex Advertising Network partner interface; demo ids
--- ("demo-interstitial-yandex", "demo-rewarded-yandex", "demo-banner-yandex") show test ads.
--- The extension's Google mediation adapter needs `[yandex] app_id_android` in game.project (AdMob app id),
--- otherwise the Google Mobile Ads SDK stops the app on start.

local log = require("fun.libs.log")

local const = require("fun.const")
local ads_events = require("fun.modules.ads.events")

local logger = log.get_logger("fun.ads.yandexmobile")

--- Banner is loaded as an inline 320x50 dp block: the extension doesn't report the real size
local BANNER_WIDTH_DP = 320
local BANNER_HEIGHT_DP = 50
--- Narrowest common phone width in dp: estimate of the display density when the engine reports scale 1
local MIN_SCREEN_WIDTH_DP = 360

---@class fun.ads.provider.yandexmobile: fun.ads.provider
local M = {}

local banner_positions_converter = {}

--- Banner size in pixels (on_banner_loaded expects pixels, like AdMob)
---@return number, number
local function get_banner_size_px()
    local scale = window.get_display_scale()
    if scale <= 1 then
        local width, height = window.get_size()
        scale = math.max(1, math.min(width, height) / MIN_SCREEN_WIDTH_DP)
    end
    return math.floor(BANNER_WIDTH_DP * scale + 0.5), math.floor(BANNER_HEIGHT_DP * scale + 0.5)
end

--- Impression data of Yandex Mobile Ads (JSON): revenueUSD, currency, revenue, precision, adUnitId, requestId,
--- network = {name, adapter}. Passed to *_paid events in the AdMob format (USD micros).
---@param paid_event event
---@param data string|nil
local function trigger_paid(paid_event, data)
    if type(data) ~= "string" then
        return
    end
    local ok, impression = pcall(json.decode, data)
    if not ok or type(impression) ~= "table" then
        logger:warn("Can't decode impression data", { data = data })
        return
    end

    local revenue_usd = tonumber(impression.revenueUSD)
    if not revenue_usd then
        return
    end
    local network = type(impression.network) == "table" and impression.network or {}
    paid_event:trigger(
        "USD",
        math.floor(revenue_usd * 1000000 + 0.5),
        impression.precision,
        impression.adUnitId or impression.blockId,
        impression.requestId,
        network.adapter,
        network.name
    )
end

---@param self table
---@param message_id number
---@param message table
local function yandexads_callback(self, message_id, message)
    local event = message.event
    if message_id == yandexads.MSG_ADS_INITED then
        logger:debug("Yandex Mobile Ads initialization complete")
        ads_events.on_initialized:trigger()

    elseif message_id == yandexads.MSG_INTERSTITIAL then
        if event == yandexads.EVENT_LOADED then
            logger:debug("Interstitial AD loaded")
            ads_events.on_interstitial_loaded:trigger()
        elseif event == yandexads.EVENT_ERROR_LOAD then
            logger:warn("Interstitial AD failed to load", { error = message.error })
            ads_events.on_interstitial_failed_to_load:trigger()
        elseif event == yandexads.EVENT_SHOWN then
            logger:debug("Interstitial AD shown")
            ads_events.on_interstitial_start:trigger()
        elseif event == yandexads.EVENT_DISMISSED then
            -- Also sent when the ad failed to show
            logger:debug("Interstitial AD dismissed")
            ads_events.on_interstitial_close:trigger()
        elseif event == yandexads.EVENT_NOT_LOADED then
            logger:error("Interstitial AD not loaded", { error = message.error })
        elseif event == yandexads.EVENT_IMPRESSION then
            trigger_paid(ads_events.on_interstitial_paid, message.data)
        end

    elseif message_id == yandexads.MSG_REWARDED then
        if event == yandexads.EVENT_LOADED then
            logger:debug("Rewarded AD loaded")
            ads_events.on_rewarded_loaded:trigger()
        elseif event == yandexads.EVENT_ERROR_LOAD then
            logger:warn("Rewarded AD failed to load", { error = message.error })
            ads_events.on_rewarded_failed_to_load:trigger()
        elseif event == yandexads.EVENT_SHOWN then
            logger:debug("Rewarded AD shown")
            ads_events.on_rewarded_start:trigger()
        elseif event == yandexads.EVENT_REWARDED then
            logger:debug("Rewarded AD earned reward")
            ads_events.on_rewarded_reward:trigger()
        elseif event == yandexads.EVENT_DISMISSED then
            -- Also sent when the ad failed to show
            logger:debug("Rewarded AD dismissed")
            ads_events.on_rewarded_close:trigger()
        elseif event == yandexads.EVENT_NOT_LOADED then
            logger:error("Rewarded AD not loaded", { error = message.error })
        elseif event == yandexads.EVENT_IMPRESSION then
            trigger_paid(ads_events.on_rewarded_paid, message.data)
        end

    elseif message_id == yandexads.MSG_BANNER then
        if event == yandexads.EVENT_LOADED then
            local width, height = get_banner_size_px()
            logger:debug("Banner AD loaded", { width = width, height = height })
            ads_events.on_banner_loaded:trigger(width, height)
        elseif event == yandexads.EVENT_ERROR_LOAD then
            logger:warn("Banner AD failed to load", { error = message.error })
            ads_events.on_banner_failed_to_load:trigger()
        elseif event == yandexads.EVENT_DESTROYED then
            logger:debug("Banner AD destroyed")
            ads_events.on_banner_destroyed:trigger()
        elseif event == yandexads.EVENT_IMPRESSION then
            trigger_paid(ads_events.on_banner_paid, message.data)
        end
    end
end

---@param ad_unit_id string
local function warn_demo_unit(ad_unit_id)
    if not sys.get_engine_info().is_debug and ad_unit_id:find("^demo%-") then
        logger:error("Yandex Mobile Ads demo unit id in a release build: no revenue", { ad_unit_id = ad_unit_id })
    end
end

---Инициализация провайдера
function M.init()
    assert(yandexads, "yandexads extension is not available at this platform")

    banner_positions_converter = {
        [const.ADS_BANNER_POSITION.TOP] = yandexads.POS_TOP_CENTER,
        [const.ADS_BANNER_POSITION.BOTTOM] = yandexads.POS_BOTTOM_CENTER,
    }
    logger:debug("Yandex Mobile Ads initialization started")
    yandexads.set_callback(yandexads_callback)
    yandexads.initialize()
end

function M.load_rewarded(ad_unit_id)
    if not yandexads then
        return
    end

    warn_demo_unit(ad_unit_id)
    logger:debug("Loading rewarded ad", { ad_unit_id = ad_unit_id })
    yandexads.load_rewarded(ad_unit_id)
end

---Показать rewarded видео
---@return boolean
function M.show_rewarded()
    if not yandexads then
        return false
    end

    if yandexads.is_rewarded_loaded() then
        logger:debug("Showing rewarded ad")
        yandexads.show_rewarded()
        return true
    end
    logger:debug("Trying to show rewarded ad, but it is not loaded")
    return false
end

function M.load_interstitial(ad_unit_id)
    if not yandexads then
        return
    end

    warn_demo_unit(ad_unit_id)
    logger:debug("Loading interstitial ad", { ad_unit_id = ad_unit_id })
    yandexads.load_interstitial(ad_unit_id)
end

---Показать interstitial видео
---@return boolean
function M.show_interstitial()
    if not yandexads then
        return false
    end

    if yandexads.is_interstitial_loaded() then
        logger:debug("Showing interstitial ad")
        yandexads.show_interstitial()
        return true
    end
    logger:debug("Trying to show interstitial ad, but it is not loaded")
    return false
end

function M.load_banner(ad_unit_id)
    if not yandexads then
        return
    end

    warn_demo_unit(ad_unit_id)
    logger:debug("Loading banner ad", { ad_unit_id = ad_unit_id })
    yandexads.load_banner(ad_unit_id, BANNER_WIDTH_DP, BANNER_HEIGHT_DP)
end

---Показать banner
---@param position fun.const.ADS_BANNER_POSITION
---@return boolean
function M.show_banner(position)
    if not yandexads then
        return false
    end

    if yandexads.is_banner_loaded() then
        logger:debug("Showing banner ad", { position = position })
        yandexads.show_banner(banner_positions_converter[position])
        -- The extension doesn't report the banner appearance
        ads_events.on_banner_start:trigger()
        return true
    end
    logger:debug("Trying to show banner ad, but it is not loaded", { position = position })
    return false
end

---Скрыть banner
function M.hide_banner()
    if not yandexads then
        return
    end

    yandexads.hide_banner()
    ads_events.on_banner_close:trigger()
end

function M.destroy_banner()
    if not yandexads then
        return
    end

    yandexads.destroy_banner()
end

---Финализация провайдера
function M.final()
    if yandexads then
        yandexads.set_callback(nil)
    end
end

return M
