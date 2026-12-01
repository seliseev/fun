-- fun/modules/iap/rustore.lua
--- IAP provider for RuStore (Pay SDK, https://www.rustore.ru/help/sdk/pay/defold).
---
--- Needs the extensions extension_rustore_core + extension_rustore_pay (library
--- https://github.com/seliseev/defold-rustore) and the project setup from its README: own Android manifest
--- with the deeplink activity and string resources with the console application id.
--- On other platforms the extension tables are empty, the provider stays disabled.
---
--- Pay SDK is asynchronous: every method answers on channels `rustore_pay_on_<method>_success|failure`
--- (subscribed once in init via rustorecore.connect), values are JSON strings.
---
--- Purchases are one-step (money is charged at once, status CONFIRMED). Pay SDK has no "consume":
--- delivery is tracked with the acknowledgement state:
---   payment -> grant (on_purchase_purchased) -> local save -> update_acknowledgement_state(ACKNOWLEDGED)
--- Granted purchase ids stay in the save until acknowledged, so a purchase returned again by get_purchases
--- (the game was closed before the acknowledgement) is never granted twice. On every launch get_purchases
--- grants paid but not granted purchases and restores owned non-consumables (on_purchase_restored).

local events = require("event.events")

local log = require("fun.libs.log")
local timex = require("fun.libs.timex")
local tablex = require("fun.libs.tablex")
local const = require("fun.const")

local saver = require("fun.modules.saver")
local target = require("fun.modules.target")
local iap_events = require("fun.modules.iap.events")

local logger = log.get_logger("fun.iap.rustore")

--- Error simpleName when the player closed the payment sheet
local ERROR_CANCELLED = "ProductPurchaseCancelled"
--- Error code "Продукт уже приобретен" (non-consumable bought again)
local ERROR_CODE_ALREADY_OWNED = 4000020

local PRODUCT_TYPE_NON_CONSUMABLE = "NON_CONSUMABLE_PRODUCT"
local STATUS_CONFIRMED = "CONFIRMED"
local ACK_ACKNOWLEDGED = "ACKNOWLEDGED"
--- Acknowledged ids are kept a while: a get_purchases answer requested before the acknowledgement may still
--- report the purchase as PENDING
local ACKNOWLEDGED_KEEP_SECONDS = 7 * 24 * 60 * 60

---@class fun.iap.provider.rustore: fun.iap.provider
local M = {
    state = {
        ---@type table<string, boolean> purchase ids that were granted but not acknowledged yet
        granted_purchases = {},
        ---@type table<string, number> purchase id -> time of the acknowledgement
        acknowledged_purchases = {}
    }
}
M.__index = M

------------------------------------------------
--- Internal helpers
------------------------------------------------

---@return boolean
local function is_available()
    return rustorepay ~= nil and rustorepay.purchase ~= nil and rustorecore ~= nil and rustorecore.connect ~= nil
end

--- Decode a JSON value from the SDK. Errors also come as JSON: {simpleName, detailMessage, code?, purchaseId?}
---@param value string|nil
---@return table|nil
local function decode(value)
    if type(value) ~= "string" or value == "" then
        return nil
    end
    local ok, result = pcall(json.decode, value)
    if not ok or type(result) ~= "table" then
        logger:warn("Can't decode RuStore response", { value = value })
        return nil
    end
    return result
end

--- Statuses come either plain ("CONFIRMED") or with the enum prefix ("ProductPurchaseStatus.CONFIRMED")
---@param status string|nil
---@param expected string
---@return boolean
local function status_is(status, expected)
    if type(status) ~= "string" then
        return false
    end
    return status == expected or status:sub(-(#expected + 1)) == "." .. expected
end

--- Цена для кнопок: amountLabel RuStore ("90.00 руб.") без копеек, если цена в целых рублях ("90 руб.")
---@param label string|nil
---@param price_in_cents number
---@return string
local function format_price(label, price_in_cents)
    label = label or ""
    if price_in_cents % 100 ~= 0 then
        return label
    end
    return (label:gsub("(%d)[%.,]00(%D)", "%1%2"):gsub("(%d)[%.,]00$", "%1"))
end

---@param product table RuStore Product: productId, title, description, price (kopecks), amountLabel, currency
---@return fun.iap.product
local function convert_to_fun_iap_product(product)
    local price_in_cents = tonumber(product.price) or 0
    return {
        id = product.productId,
        title = product.title or product.productId,
        description = product.description or "",
        price = price_in_cents / 100,
        price_in_cents = price_in_cents,
        price_string = format_price(product.amountLabel, price_in_cents),
        currency_code = product.currency or "RUB",
    }
end

---@param product_id string
---@param state string
---@param purchase table|nil
---@return fun.iap.transaction
local function make_transaction(product_id, state, purchase)
    return {
        product_id = product_id,
        state = state,
        transaction_id = purchase and purchase.purchaseId or nil,
        receipt = purchase and purchase.invoiceId or nil,
        signature = nil,
        original_json = nil,
    }
end

---@param purchase_id string
---@return boolean
local function is_granted(purchase_id)
    return M.state.granted_purchases[purchase_id] ~= nil or M.state.acknowledged_purchases[purchase_id] ~= nil
end

---@param self fun.iap.provider.rustore
---@param product_id string
---@param product_type string|nil productType from the purchase, if known
---@return boolean
local function is_non_consumable(self, product_id, product_type)
    if product_type then
        return product_type == PRODUCT_TYPE_NON_CONSUMABLE
    end
    return tablex.contains(self.non_consumable_products, product_id)
end

--- Mark the purchase as delivered. Failure is not critical: the purchase stays PENDING and is
--- acknowledged on the next launch (its id is in granted_purchases, so it is not granted again).
---@param purchase_id string
local function acknowledge(purchase_id)
    rustorepay.update_acknowledgement_state(purchase_id, RuStorePayEnums.AcknowledgementState.ACKNOWLEDGED)
end

--- Grant a paid purchase (new or returned by get_purchases) and acknowledge it.
--- Not acknowledged = not delivered yet (also UNKNOWN: granted_purchases protects from a second grant).
--- A non-consumable delivered earlier (acknowledged) is only restored: no reward popup, no revenue.
---@param self fun.iap.provider.rustore
---@param purchase table @{purchaseId, productId, productType?, acknowledgementState?}
---@param is_restore boolean @true when the purchase comes from get_purchases
local function on_purchase_paid(self, purchase, is_restore)
    local product_id = purchase.productId
    local purchase_id = purchase.purchaseId
    if not product_id or not purchase_id then
        logger:error("RuStore purchase without productId/purchaseId", { purchase = purchase })
        return
    end

    local is_delivered = purchase.acknowledgementState == ACK_ACKNOWLEDGED or M.state.acknowledged_purchases[purchase_id] ~= nil

    if is_delivered then
        if is_non_consumable(self, product_id, purchase.productType) then
            iap_events.on_purchase_restored:trigger(make_transaction(product_id, "restored", purchase))
        end
        return
    end

    if is_granted(purchase_id) then
        logger:info("Purchase already granted, acknowledging", { product_id = product_id, purchase_id = purchase_id })
    else
        logger:info("Granting RuStore purchase", { product_id = product_id, purchase_id = purchase_id, is_restore = is_restore })
        M.state.granted_purchases[purchase_id] = true
        iap_events.on_purchase_purchased:trigger(make_transaction(product_id, "purchased", purchase))
        saver.save()
    end
    acknowledge(purchase_id)
end

------------------------------------------------
--- SDK callbacks
------------------------------------------------

local function on_get_products_success(_, _, value)
    local products = decode(value)
    if not products then
        iap_events.on_list_products:trigger(false, {}, { error = "Bad RuStore products response" })
        return
    end

    local result = tablex.map(products, convert_to_fun_iap_product)
    logger:debug("RuStore products received", { count = #result })
    if #result == 0 then
        iap_events.on_list_products:trigger(false, {}, { error = "No products from RuStore. Check that they are published in RuStore Console." })
        return
    end
    iap_events.on_list_products:trigger(true, result, nil)
end

local function on_get_products_failure(_, _, value)
    local err = decode(value) or { error = value }
    logger:warn("get_products failed", { error = err })
    iap_events.on_list_products:trigger(false, {}, err)
end

local function on_purchase_success(_, _, value)
    local result = decode(value)
    local product_id = result and result.productId
    if product_id then
        M.pending_purchases[product_id] = nil
    end
    if not result or not result.purchaseId then
        logger:error("Bad RuStore purchase result", { value = value })
        iap_events.on_purchase_error:trigger({ error = "Bad RuStore purchase result" })
        return
    end

    logger:info("RuStore purchase paid", { product_id = product_id, purchase_id = result.purchaseId, sandbox = result.sandbox })
    on_purchase_paid(M, result, false)
end

local function on_purchase_failure(_, _, value, product_id)
    local err = decode(value) or { error = value }
    if product_id then
        M.pending_purchases[product_id] = nil
    end

    if err.simpleName == ERROR_CANCELLED then
        logger:info("RuStore purchase cancelled", { product_id = product_id, error = err })
        iap_events.on_purchase_error:trigger({ reason = 1, error = err })
    elseif product_id then
        logger:warn("RuStore purchase failed", { product_id = product_id, error = err, already_owned = tonumber(err.code) == ERROR_CODE_ALREADY_OWNED })
        iap_events.on_purchase_failed:trigger(make_transaction(product_id, "failed", nil), err)
    else
        logger:warn("RuStore purchase failed", { error = err })
        iap_events.on_purchase_error:trigger(err)
    end

    -- The sheet may be closed after a successful payment, and "already owned" (a non-consumable bought on
    -- another device) means a purchase to restore: get_purchases grants everything paid but not delivered yet
    M:restore()
end

local function on_get_purchases_success(_, _, value)
    local purchases = decode(value)
    if not purchases then
        return
    end

    for _, purchase in ipairs(purchases) do
        if status_is(purchase.status, STATUS_CONFIRMED) then
            on_purchase_paid(M, purchase, true)
        end
    end
end

local function on_get_purchases_failure(_, _, value)
    logger:warn("get_purchases failed", { error = decode(value) or value })
end

local function on_update_acknowledgement_state_success(_, _, purchase_id)
    if not purchase_id then
        return
    end
    M.state.granted_purchases[purchase_id] = nil
    M.state.acknowledged_purchases[purchase_id] = timex.get_time()
    saver.save()
end

--- A payment may complete while the game is in the background (bank app, СБП): check again on return
local function on_game_focus()
    M:restore()
end

local function on_update_acknowledgement_state_failure(_, _, value, purchase_id)
    logger:warn("update_acknowledgement_state failed, retry on next launch", { purchase_id = purchase_id, error = decode(value) or value })
end

------------------------------------------------
--- Provider lifecycle
------------------------------------------------

---Инициализация провайдера
function M:init()
    saver.bind_save_state("fun.iap.rustore", M.state)
    M.state.acknowledged_purchases = M.state.acknowledged_purchases or {}
    local now = timex.get_time()
    for purchase_id, time in pairs(M.state.acknowledged_purchases) do
        if now - time > ACKNOWLEDGED_KEEP_SECONDS then
            M.state.acknowledged_purchases[purchase_id] = nil
        end
    end

    self.non_consumable_products = target.get_module_parameter("iap", "non_consumable_products") or {}
    self.pending_purchases = {} -- product_id -> true while the payment sheet is open

    if not is_available() then
        logger:error("RuStore Pay extension is not available on this platform, RuStore IAP is disabled")
        return
    end

    rustorecore.connect("rustore_pay_on_get_products_success", on_get_products_success)
    rustorecore.connect("rustore_pay_on_get_products_failure", on_get_products_failure)
    rustorecore.connect("rustore_pay_on_purchase_success", on_purchase_success)
    rustorecore.connect("rustore_pay_on_purchase_failure", on_purchase_failure)
    rustorecore.connect("rustore_pay_on_get_purchases_success", on_get_purchases_success)
    rustorecore.connect("rustore_pay_on_get_purchases_failure", on_get_purchases_failure)
    rustorecore.connect("rustore_pay_on_update_acknowledgement_state_success", on_update_acknowledgement_state_success)
    rustorecore.connect("rustore_pay_on_update_acknowledgement_state_failure", on_update_acknowledgement_state_failure)

    events.subscribe(const.EVENTS.GAME_FOCUS, on_game_focus)

    -- Purchases paid in a previous session but not granted (the game was closed during the payment)
    self:restore()
end

---Финализация (опционально)
function M:final()
    events.unsubscribe(const.EVENTS.GAME_FOCUS, on_game_focus)
end

------------------------------------------------
--- Catalog
------------------------------------------------

--- Products are available without RuStore installed and without authorization.
---@param product_ids string[]
function M:list_products(product_ids)
    if not is_available() then
        iap_events.on_list_products:trigger(false, {}, { error = "RuStore Pay extension is not available" })
        return
    end

    logger:debug("List products", { product_ids = product_ids })
    rustorepay.get_products(product_ids)
end

------------------------------------------------
--- Purchase flow
------------------------------------------------

---Купить продукт
---@param product_id string
---@return boolean
function M:purchase(product_id)
    if not is_available() then
        logger:error("Cannot purchase, RuStore Pay is not available", { product_id = product_id })
        iap_events.on_purchase_error:trigger({ error = "RuStore Pay is not available" })
        return false
    end

    if self.pending_purchases[product_id] then
        logger:warn("Purchase already in progress", { product_id = product_id })
        return false
    end
    self.pending_purchases[product_id] = true

    iap_events.on_purchase_start:trigger(make_transaction(product_id, "purchasing", nil))

    rustorepay.purchase(json.encode({ productId = product_id }), RuStorePayEnums.PreferredPurchaseType.ONE_STEP, RuStorePayEnums.SdkTheme.LIGHT)
    return true
end

------------------------------------------------
--- Restore / not delivered purchases
------------------------------------------------

--- get_purchases returns PAID and CONFIRMED purchases: CONFIRMED ones that are not acknowledged yet are granted,
--- delivered non-consumables are restored. Called on launch, on return to the game and after a failed purchase.
function M:restore()
    if not is_available() then
        return
    end

    rustorepay.get_purchases()
end

---Завершить транзакцию - в RuStore это update_acknowledgement_state, см. on_purchase_paid
---@param transaction_id string
function M:finish_transaction(transaction_id) end

return M
