-- fun/modules/appupdate/appupdate.lua
--- In-app updates: the game checks the store for a new version, offers it and installs it after the download.
--- Target section "appupdate": { "provider": "rustore", "prompt_cooldown_hours": 24, "check_cooldown_minutes": 60 }.
--- Without the section (or without the provider's SDK on the platform) the module does nothing.
---
--- Flow:
---   1. On start and on return to the game (not more often than check_cooldown_minutes) - check for an update.
---   2. A new version - the store offers it with its own dialog (not more often than prompt_cooldown_hours for the
---      same version, so a player who said «later» is not asked on every launch); the download goes in the background.
---   3. Downloaded (now or in a previous session) - on_update_downloaded; the game asks the player when convenient
---      (take_restart_prompt) and calls complete_update: the store installs the update and restarts the app.
---
--- Providers: rustore (fun/modules/appupdate/rustore.lua).

local event = require("event.event")
local events = require("event.events")

local log = require("fun.libs.log")
local timex = require("fun.libs.timex")
local const = require("fun.const")
local saver = require("fun.modules.saver")
local target = require("fun.modules.target")

local logger = log.get_logger("fun.appupdate")

--- @class fun.appupdate.events.on_update_downloaded: event
--- @field trigger fun(_)
--- @field subscribe fun(_, callback: fun(), _)

---@class fun.appupdate
local M = {
    state = {
        --- versionCode, which the store last offered, and when
        prompted_version = 0,
        prompted_time = 0,
    },
    config = {
        prompt_cooldown_hours = 24,
        check_cooldown_minutes = 60,
    },
    runtime = {
        ---@type table|nil
        provider = nil,
        last_check_time = 0,
        is_downloaded = false,
        is_restart_prompted = false,
    },
}

M.on_update_downloaded = event.create() --[[@as fun.appupdate.events.on_update_downloaded]]

local PROVIDERS = {
    rustore = require("fun.modules.appupdate.rustore"),
}

local function set_downloaded()
    if M.runtime.is_downloaded then
        return
    end
    M.runtime.is_downloaded = true
    M.on_update_downloaded:trigger()
end

---@param info table @{is_available, is_in_progress, is_downloaded, version_code}
local function on_info(info)
    if info.is_downloaded then
        set_downloaded()
        return
    end
    if not info.is_available then
        return
    end

    local now = timex.get_time()
    local is_same_version = M.state.prompted_version == info.version_code
    if is_same_version and now - M.state.prompted_time < M.config.prompt_cooldown_hours * 3600 then
        logger:debug("Update offered recently, skipping", { version_code = info.version_code })
        return
    end
    M.state.prompted_version = info.version_code or 0
    M.state.prompted_time = now
    saver.save()
    M.runtime.provider.start_update()
end

---@param is_accepted boolean
local function on_flow_result(is_accepted)
    logger:info("Update offer " .. (is_accepted and "accepted" or "declined"))
end

local function check()
    local now = timex.get_time()
    if now - M.runtime.last_check_time < M.config.check_cooldown_minutes * 60 or M.runtime.is_downloaded then
        return
    end
    M.runtime.last_check_time = now
    M.runtime.provider.check()
end

local function on_game_focus()
    check()
end

--- Is a new version downloaded and waiting for complete_update
---@return boolean
function M.is_update_downloaded()
    return M.runtime.is_downloaded
end

--- True once per session when the downloaded update should be offered to the player (restart now / later)
---@return boolean
function M.take_restart_prompt()
    if not M.runtime.is_downloaded or M.runtime.is_restart_prompted then
        return false
    end
    M.runtime.is_restart_prompted = true
    return true
end

--- Install the downloaded update: the store restarts the app
function M.complete_update()
    if not M.runtime.is_downloaded or not M.runtime.provider then
        logger:warn("No downloaded update to install")
        return
    end
    saver.save()
    M.runtime.provider.complete_update()
end

--- Tests and cheats: pretend the update is downloaded (or reset)
---@param is_downloaded boolean
function M.set_downloaded(is_downloaded)
    M.runtime.is_restart_prompted = false
    if is_downloaded then
        M.runtime.is_downloaded = false
        set_downloaded()
    else
        M.runtime.is_downloaded = false
    end
end

function M.fun_init()
    saver.bind_save_state("fun.appupdate", M.state)
    if not target.has_module("appupdate") then
        return
    end
    local config = target.get_module_config("appupdate")
    M.config.prompt_cooldown_hours = config.prompt_cooldown_hours or M.config.prompt_cooldown_hours
    M.config.check_cooldown_minutes = config.check_cooldown_minutes or M.config.check_cooldown_minutes

    local provider = PROVIDERS[config.provider]
    if not provider then
        logger:error("Unknown appupdate provider", { provider = config.provider })
        return
    end
    if not provider.init({ on_info = on_info, on_downloaded = set_downloaded, on_flow_result = on_flow_result }) then
        return
    end
    M.runtime.provider = provider
    events.subscribe(const.EVENTS.GAME_FOCUS, on_game_focus)
    logger:info("App update initialized", { provider = config.provider })
end

function M.fun_post_init()
    if M.runtime.provider then
        check()
    end
end

function M.fun_final()
    if M.runtime.provider then
        events.unsubscribe(const.EVENTS.GAME_FOCUS, on_game_focus)
        M.runtime.provider.final()
    end
end

return M
