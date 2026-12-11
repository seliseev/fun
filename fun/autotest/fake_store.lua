--- Предсказуемые покупки для сценариев: dummy-провайдер IAP завершает покупку случайно (50/50),
--- здесь результат задает сценарий. Обязательно вызвать restore() в конце сценария

local iap_dummy = require("fun.modules.iap.dummy")
local iap_events = require("fun.modules.iap.events")
local iapservice = require("fun.modules.iapservice")

---@class fun.autotest.fake_store
local M = {}

local original_purchase = iap_dummy.purchase
--- Продукты лотов до set_prices(): sku -> product (false - продукта не было)
local original_products = nil

--- Следующие покупки завершатся с заданным результатом
---@param is_success boolean
function M.set_result(is_success)
	iap_dummy.purchase = function(_, product_id)
		local transaction = { product_id = product_id, state = "autotest", transaction_id = "autotest_" .. product_id, receipt = "autotest" }
		timer.delay(0.1, false, function()
			iap_events.on_purchase_start:trigger(transaction)
		end)
		timer.delay(0.3, false, function()
			if is_success then
				iap_events.on_purchase_purchased:trigger(transaction, nil)
			else
				iap_events.on_purchase_failed:trigger(transaction, { error = "autotest" })
			end
		end)
		return true
	end
end

--- Следующая покупка зависнет в ожидании (отложенная оплата Google Play): придет только начало покупки.
--- Возвращает функцию, которая завершит ее успешно
---@return fun()
function M.set_pending()
	local transaction = nil
	iap_dummy.purchase = function(_, product_id)
		transaction = { product_id = product_id, state = "autotest", transaction_id = "autotest_" .. product_id, receipt = "autotest" }
		timer.delay(0.1, false, function()
			iap_events.on_purchase_start:trigger(transaction)
		end)
		return true
	end
	return function()
		iap_events.on_purchase_purchased:trigger(transaction, nil)
	end
end

--- Цены продуктов из usd_price лотов (dummy-провайдер отдает случайные $1.99 / $4.99)
function M.set_prices()
	original_products = original_products or {}
	for sku, lot in pairs(iapservice.runtime.lots) do
		if original_products[sku] == nil then
			original_products[sku] = lot.product or false
		end
		lot.product = {
			id = iapservice.runtime.sku_to_product_id[sku] or sku,
			title = sku,
			description = sku,
			price = lot.usd_price,
			price_in_cents = math.floor(lot.usd_price * 100 + 0.5),
			price_string = string.format("$%.2f", lot.usd_price),
			currency_code = "USD",
		}
	end
end

--- Вернуть обычный dummy-провайдер и его продукты
function M.restore()
	iap_dummy.purchase = original_purchase
	if original_products then
		for sku, product in pairs(original_products) do
			iapservice.runtime.lots[sku].product = product or nil
		end
		original_products = nil
	end
end

return M
