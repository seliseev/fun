-- fun/modules/rustore_review.lua
--- System rate dialog of RuStore (Review SDK, https://www.rustore.ru/help/sdk/reviews-ratings/defold).
--- Used by fun.modules.rateus when the target sets "rateus": { "provider": "rustore" }.
---
--- Needs extension_rustore_core + extension_rustore_review (library https://github.com/seliseev/defold-rustore).
--- Flow: request_review_flow (prepares the dialog) -> launch_review_flow. RuStore decides itself whether to show
--- the dialog (rate limits, the app must be published, the player signed in). If the flow can't be prepared,
--- the app page in RuStore is opened instead: the player already agreed to rate in the custom window.

local log = require("fun.libs.log")

local logger = log.get_logger("fun.rustore_review")

local RUSTORE_APP_URL = "https://www.rustore.ru/catalog/app/"

local M = {
    is_inited = false
}

---@return boolean
function M.is_available()
    return rustorereview ~= nil and rustorereview.init ~= nil and rustorecore ~= nil and rustorecore.connect ~= nil
end

--- Open the game page in RuStore (the app if installed, otherwise the browser)
function M.open_app_page()
    sys.open_url(RUSTORE_APP_URL .. sys.get_config_string("android.package", ""))
end

local function on_request_success()
    logger:debug("Review flow prepared, launching")
    rustorereview.launch_review_flow()
end

local function on_request_failure(_, _, value)
    logger:warn("request_review_flow failed, opening the app page", { error = value })
    M.open_app_page()
end

local function on_launch_success()
    logger:debug("Review flow finished")
end

local function on_launch_failure(_, _, value)
    logger:warn("launch_review_flow failed, opening the app page", { error = value })
    M.open_app_page()
end

--- Subscribe to the SDK channels and init it. Call from a script context (FUN init).
function M.init()
    if M.is_inited or not M.is_available() then
        return
    end

    rustorecore.connect("rustore_request_review_flow_success", on_request_success)
    rustorecore.connect("rustore_request_review_flow_failure", on_request_failure)
    rustorecore.connect("rustore_launch_review_flow_success", on_launch_success)
    rustorecore.connect("rustore_launch_review_flow_failure", on_launch_failure)
    rustorereview.init()
    M.is_inited = true
end

--- Show the system rate dialog
function M.show()
    if not M.is_inited then
        logger:warn("RuStore review is not available, opening the app page")
        M.open_app_page()
        return
    end

    rustorereview.request_review_flow()
end

return M
