-- fun/modules/mmp/interface.lua
--- Интерфейс MMP провайдеров (Tenjin, AppMetrica, ...)
--- Все провайдеры должны реализовывать эти методы. Провайдер вызывается только из фасада fun.modules.mmp:
--- фасад сам подписывается на покупки и доход с рекламы и передаёт провайдеру нормализованные данные.

--- Покупка, завершённая в IAP
---@class fun.mmp.purchase
---@field product_id string Идентификатор продукта в сторе
---@field currency string Код валюты (ISO 4217) из стора
---@field price number Цена в валюте currency (не micros)
---@field quantity integer Количество (всегда 1)
---@field original_json string|nil Google Play: данные покупки (чек), для других сторов nil
---@field signature string|nil Google Play: подпись данных покупки, для других сторов nil
---@field transaction_id string|nil Идентификатор транзакции (заказа) в сторе

--- Доход с показа рекламы (ILRD) в формате события ads_events.on_*_paid
---@class fun.mmp.ad_revenue
---@field ads_provider string Провайдер рекламы FUN: "admob", "yandex_mobile", ... (fun.ads.PROVIDERS)
---@field ad_type "interstitial"|"rewarded"|"banner"
---@field currency string Код валюты дохода
---@field value_micros integer Доход в micros (доход * 1 000 000)
---@field precision number|string|nil Точность: число AdMob (0..3) или строка провайдера рекламы
---@field ad_unit_id string|nil
---@field response_id string|nil
---@field adapter string|nil Класс адаптера медиации
---@field ad_source_name string|nil Имя сети-источника в медиации

---@class fun.mmp.provider
local M = {}

---Есть ли SDK провайдера на этой платформе (нативное расширение). Нет - провайдер не инициализируется
---@return boolean
function M.is_available()
    return false
end

---Инициализация SDK
---@param config table Секция провайдера из target "mmp" (например "mmp": { "appmetrica": {...} })
---@return boolean @true - SDK запущен и готов принимать события
function M.init(config)
    return false
end

---Пользовательское событие
---@param name string Имя события
---@param value integer|nil Целое значение события (номер уровня и т.п.)
---@param params table|nil Параметры события для провайдеров, которые их поддерживают
function M.send_event(name, value, params) end

---Покупка
---@param purchase fun.mmp.purchase
function M.report_purchase(purchase) end

---Доход с показа рекламы
---@param ad_revenue fun.mmp.ad_revenue
function M.report_ad_revenue(ad_revenue) end

---Финализация провайдера
function M.final() end

return M
