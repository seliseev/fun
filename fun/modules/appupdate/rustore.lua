-- fun/modules/appupdate/rustore.lua
--- Provider of fun.modules.appupdate for RuStore (In-app updates SDK, https://www.rustore.ru/help/sdk/updates/defold).
---
--- Needs extension_rustore_core + extension_rustore_appupdate (library https://github.com/seliseev/defold-rustore,
--- 1.1.0+). No project settings. On other platforms the extension tables are empty - the provider stays disabled.
---
--- SDK flow: get_appupdateinfo -> (updateAvailability == UPDATE_AVAILABLE) start_update_flow_delayed: RuStore shows
--- its dialog, downloads in the background; install state comes to the listener -> DOWNLOADED ->
--- complete_update_flexible: RuStore installs the update and restarts the app.
--- AppUpdateInfo is single-use: every start needs a fresh get_appupdateinfo.

local log = require("fun.libs.log")

local logger = log.get_logger("fun.appupdate.rustore")

---@class fun.appupdate.provider.rustore
local M = {
    ---@type table|nil callbacks of fun.modules.appupdate: on_info(info), on_downloaded(), on_flow_result(is_accepted)
    handlers = nil,
}

---@param value string|nil
---@return table|nil
local function decode(value)
    if type(value) ~= "string" or value == "" then
        return nil
    end
    local ok, result = pcall(json.decode, value)
    return ok and type(result) == "table" and result or nil
end

---@return boolean
function M.is_available()
    return rustoreappupdate ~= nil and rustoreappupdate.init ~= nil and rustorecore ~= nil and rustorecore.connect ~= nil
end

local function on_info_success(_, _, value)
    local info = decode(value)
    if not info then
        logger:warn("Bad AppUpdateInfo", { value = value })
        return
    end
    local enums = RuStoreAppUpdateEnums
    local result = {
        is_available = info.updateAvailability == enums.UpdateAvailability.UPDATE_AVAILABLE,
        is_in_progress = info.updateAvailability == enums.UpdateAvailability.DEVELOPER_TRIGGERED_UPDATE_IN_PROGRESS,
        is_downloaded = info.installStatus == enums.InstallStatus.DOWNLOADED,
        version_code = info.availableVersionCode,
    }
    logger:info("AppUpdateInfo", result)
    M.handlers.on_info(result)
end

local function on_info_failure(_, _, value)
    -- RuStore не установлен/устарел, игрок не авторизован и т.п.: обновление через SDK недоступно, игроку не показываем
    logger:info("get_appupdateinfo failed", { error = decode(value) or value })
end

local function on_flow_success(_, _, value)
    local result = decode(value) or {}
    local is_accepted = result.flowResult == RuStoreAppUpdateEnums.UpdateFlowResult.RESULT_OK
    logger:info("Update flow result", { flow_result = result.flowResult, is_accepted = is_accepted })
    M.handlers.on_flow_result(is_accepted)
end

local function on_flow_failure(_, _, value)
    logger:warn("start_update_flow failed", { error = decode(value) or value })
end

local function on_complete_failure(_, _, value)
    logger:warn("complete_update failed", { error = decode(value) or value })
end

local function on_state_updated(_, _, value)
    local state = decode(value)
    if not state then
        return
    end
    local status = RuStoreAppUpdateEnums.InstallStatus
    if state.installStatus == status.DOWNLOADED then
        logger:info("Update downloaded")
        M.handlers.on_downloaded()
    elseif state.installStatus == status.FAILED then
        logger:warn("Update download failed", { error_code = state.installErrorCode })
    end
end

---@param handlers table
---@return boolean @false - SDK is not available
function M.init(handlers)
    M.handlers = handlers
    if not M.is_available() then
        logger:warn("RuStore AppUpdate extension is not available on this platform")
        return false
    end
    rustorecore.connect("rustore_get_app_update_info_success", on_info_success)
    rustorecore.connect("rustore_get_app_update_info_failure", on_info_failure)
    rustorecore.connect("rustore_start_update_flow_success", on_flow_success)
    rustorecore.connect("rustore_start_update_flow_failure", on_flow_failure)
    rustorecore.connect("rustore_complete_update_failure", on_complete_failure)
    rustorecore.connect("rustore_on_state_updated", on_state_updated)
    rustoreappupdate.init()
    rustoreappupdate.register_listener()
    return true
end

--- Request AppUpdateInfo; the answer comes to handlers.on_info
function M.check()
    rustoreappupdate.get_appupdateinfo()
end

--- Offer the update: RuStore dialog, background download. Call right after on_info (the info is single-use).
function M.start_update()
    rustoreappupdate.start_update_flow_delayed()
end

--- Install the downloaded update: RuStore restarts the app
function M.complete_update()
    rustoreappupdate.complete_update_flexible()
end

function M.final()
    if M.is_available() then
        rustoreappupdate.unregister_listener()
    end
end

return M
