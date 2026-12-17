# FUN

In-house framework for Defold games: module lifecycle, save, wallet/tokens, gamedata,
targets, localization, ads, IAP, no-ads, analytics, MMP, sound, rate us, segmentation, lucky wheel,
Yandex Games integration.

## Installation

Add the library to `game.project` → `[project] dependencies`:

```
https://github.com/seliseev/fun/archive/refs/tags/<version>.zip
```

The repository is private, so use basic auth with credentials from environment variables
(see [Defold libraries](https://defold.com/manuals/libraries/#basic-access-authentication)):

```
https://__FUN_GITHUB_USER__:__FUN_GITHUB_TOKEN__@github.com/seliseev/fun/archive/refs/tags/<version>.zip
```

### Required dependencies

Defold dependencies are not transitive — the host project must provide:

| Require path | Library |
|---|---|
| `event.*` | [Insality/defold-event](https://github.com/Insality/defold-event) 21 |
| `saver.*` | [Insality/defold-saver](https://github.com/Insality/defold-saver) 5 |
| `tweener.*` | [Insality/defold-tweener](https://github.com/Insality/defold-tweener) 6 |
| `token.*` | [Insality/defold-token](https://github.com/Insality/defold-token) 9 |
| `druid.*` | [Insality/druid](https://github.com/Insality/druid) 1.x |
| `monarch.*` | [britzl/monarch](https://github.com/britzl/monarch) |
| `stately.*` | [britzl/stately](https://github.com/britzl/stately) |
| `yagames.*` | [indiesoftby/defold-yagames](https://github.com/indiesoftby/defold-yagames) 0.19.0 (mock on non-HTML5) |

Vibration (`fun.modules.vibrate`) works through the optional
[seliseev/defold-haptic](https://github.com/seliseev/defold-haptic) extension (iOS, Android, HTML5).
Without it every vibrate call is a no-op.

Store SDKs (admob, iap, firebase, facebook, gameanalytics, tenjin, appmetrica …) are needed only for
the providers selected by the target.

RuStore (Android): target sections `"iap": { "provider": "rustore", "non_consumable_products": [...] }`
(`fun/modules/iap/rustore.lua`, Pay SDK) and `"rateus": { "provider": "rustore" }` (`fun/modules/rustore_review.lua`,
Review SDK) need the library [seliseev/defold-rustore](https://github.com/seliseev/defold-rustore) plus the project
setup from its README (own Android manifest, string resources with the console app id). Paid purchases are granted,
saved, then acknowledged; not delivered ones are granted on the next launch.
`"ads": { "provider": "yandex_mobile" }` (`fun/modules/ads/yandexmobile.lua`) works with
[osov/defold-yandex-easy-monetization](https://github.com/osov/defold-yandex-easy-monetization) (Yandex Mobile Ads
with mediation, incl. VK Ads/myTarget); its Google adapter needs `[yandex] app_id_android`. The Yandex Games integration (`fun.modules.yagames`: SDK init,
cloud saves, pause/resume, language) runs only when the current target has a `"yagames": {}` section
in `targets.json`.
In-app updates (`fun/modules/appupdate/`): `"appupdate": { "provider": "rustore" }` checks the store on start and on
return to the game, the store offers a new version with its own dialog and downloads it; when it is downloaded
`appupdate.on_update_downloaded` fires and the game asks the player (`take_restart_prompt` once per session) and
calls `complete_update` (the store installs it and restarts the app). Optional `prompt_cooldown_hours` (24) and
`check_cooldown_minutes` (60). RuStore needs `extension_rustore_appupdate` (defold-rustore 1.1.0+).

MMP (`fun.modules.mmp`): attribution, purchases and ad revenue go to one MMP provider chosen by the target:

```json
"mmp": {
    "provider": "appmetrica",
    "appmetrica": { "api_key": "...", "report_yandex_ad_revenue": false },
    "tenjin": { "api_key": "...", "app_store": "other" }
}
```

- `provider`: `tenjin`, `appmetrica` or `dummy` (logs only). Without `provider`, a `tenjin` key selects Tenjin
  (configs made before providers keep working). Only the section of the chosen provider is used.
- The facade subscribes to `iap.events.on_purchase_purchased` and `ads.events.on_{interstitial,rewarded,banner}_paid`
  itself and passes normalized `fun.mmp.purchase` / `fun.mmp.ad_revenue` to the provider
  (`fun/modules/mmp/interface.lua`). New provider: implement the interface in `fun/modules/mmp/<name>.lua`
  and add it to `get_provider_list()` in `fun/modules/mmp.lua`.
- No SDK on the platform (editor, web, iOS for AppMetrica) → warning in the log, every call is a no-op.
- `mmp.send_event(name, value, params)` — custom event; `mmp.is_initialized()`, `mmp.get_provider_name()`.
- Tenjin (extension `tenjin`): `app_store` is `googleplay` (default), `amazon` or `other` (RuStore and other stores;
  purchases go to Tenjin without a Google Play receipt, i.e. unverified). Ad revenue (ILRD) is sent only for AdMob.
- AppMetrica (extension `appmetrica` from [defold-appmetrica](https://github.com/seliseev/defold-appmetrica), Android): `api_key`
  required; optional `logs`, `session_timeout`, `crash_reporting`, `location_tracking`, `data_sending_enabled`,
  `user_profile_id` are passed to `appmetrica.activate` (defold-appmetrica 1.0.1+ returns `false` when activation
  fails → the provider stays off with an error in the log). Purchases → `report_revenue` (Google Play receipt when
  present, `OrderID` = transaction id), ad revenue → `report_ad_revenue` (AdMob and other networks). Yandex Mobile Ads
  revenue is not sent by FUN: Ads SDK reports it to AppMetrica itself ("Sync with Ads SDK" in the AppMetrica
  console); `"report_yandex_ad_revenue": true` sends it manually if the sync is off — never both, or revenue doubles. FUN logs this at init
  (info) while the flag is off; check on a device that Yandex revenue really shows up in AppMetrica.

Game events go to the MMP through the analytics provider `mmp` (`"analytics": { "mmp": {} }`, needs `mmp`
configured; the old name `"tenjin": {}` works the same): `analytics.progression_start("level", 12)` → event
`level_start` (Tenjin: value 12; AppMetrica: params `{ level = 12 }`), `progression_complete` → `level_complete`.
No other analytics events go to the MMP.

## Usage

- Add `/fun/fun.collection` (via a collection proxy or directly) to the bootstrap collection.
- Register game modules with `fun.register_module(name, module)` before init, wait for
  `fun.on_fun_inited`.
- Work with currencies through `fun.modules.wallet` (container `wallet` of defold-token). Subscribe to
  `wallet.on_change(token_id, amount, delta, reason_category, reason_id)` instead of `token.on_token_change`:
  wallet passes `reason_category`/`reason_id` to defold-token as one `reason` table.
- A game whose server owns the money keeps the wallet as a mirror: `wallet.apply_server(server_wallet, visual_later)`
  sets every token to the server value (an increase can wait for a coin flight, a decrease is shown at once).
- Settings (`fun/ext.properties`, section `[fun]`): `target`, `gamedata_path`,
  `targets_data_path`. Defaults point to `/assets/*.json` in the host project.
- Save migrations: `fun.modules.saver.set_migrations({ m1, m2, ... })` before FUN init. Migration N is
  `function(game_state, logger)` and changes the raw save table in place. It runs once per save: on the local save
  before modules bind their sections, and on cloud data (`saver.override_state`) before it is applied. Never remove
  or reorder migrations. Cloud data may lack sections added later - those keep their local values.
- Remote balance: `gamedata.set_remote(data, version)` caches sections from a server; from the next launch they
  replace the same sections of the built-in `gamedata.json`. The cache is dropped when the built-in file changes
  (new game version). `gamedata.get_remote_version()` returns the cached version.
- Cheat panel and FPS/memory overlay (debug engine only): add `/fun/cheats/cheats.gui` to a game object above the game proxy and give it
  `acquire_input_focus` after the proxy owner. Register items from the game with `fun.cheats.cheats`:
  `button(tab, text, on_click)`, `value(tab, title, get, set)`, `token(tab, title, token_id)`,
  `events(tab, list)`. Tab `general` with RESET PROGRESS (keeps `keep_keys`) is always there;
  `enabled = false` hides both (autotest), `open_offset` moves the CHEATS button, `stats_y` the FPS box (it sits at the left edge and can be dragged).
  Example items: `example/cheats.lua`.

### Lucky wheel

`fun.modules.lucky_wheel` is the business logic of a daily wheel of fortune; the game draws the window and the button.
The rules live in `fun/lucky_wheel/core.lua` — plain Lua 5.1 without Defold, FUN or Nakama, shared by the client and
the server.

- A day gives 1 free spin and `extra_spins_per_day` extra spins: for a rewarded video or, in a config with
  `extra_spin: "iap"`, for a purchase. The free spin plays `free_sectors` (`{ token, weight, value }`); after it the
  wheel is "upgraded" to `extra_sectors` (`{ token, weight, values[] }`, same order). On the upgraded wheel the sector
  that fell moves to the next column of its `values` (the last column is the cap); `sector_levels` are shared by all
  sets. A spin belongs to the day it started in: the reset waits for the spin animation, a video, a purchase or a
  server reply.
- Sectors are picked by `weight` within their set. A `jackpot: true` sector falls at most once per
  `jackpot_cooldown_hours` (default 24, `0` = no limit; its weight is 0 meanwhile). The cooldown is real time, not the
  wheel's day; if the clock is moved back before the last jackpot, the cooldown restarts from the new time.
- A paid spin is the token `spin_token` given by the lot `sku`: the purchase (also deferred or restored) only grants
  the token, a spin spends it, always on the paid set (`iap_sectors`), even if the player has left the paying cohort.
  A purchase made from the open window spins as soon as the token is in the wallet; otherwise the token waits for
  the next «Spin».

Two modes:

- **Local** (default, games without a server). Config — gamedata section `lucky_wheel`: `wheel` with `configs` +
  `cohorts` (segmentation, like `levelchest`; config fields `is_enabled`, `extra_spins_per_day`, `extra_spin`,
  `jackpot_cooldown_hours`, `free_sectors`, `extra_sectors`), optional ids `placement` (`lucky_wheel`), `sku`
  (`lucky_wheel_spin`), `spin_token` (`wheel_spin`), `iap_config` (`iap`, the config whose `extra_sectors` is the paid
  set). The day ends at local midnight; the date has to grow (moving the clock back gives no reset). The result is
  picked and granted before the animation (`wallet.add`, reason `lucky_wheel:<spin type>`, saved,
  `fun_yagames.flush()` after a paid spin) — closing the game mid-spin loses nothing. Save section `fun.lucky_wheel`:
  `day`, `spins_used`, `sector_levels`, `jackpot_time`, `autoshow_day`.
- **Server** (Nakama; the server owns the money). The server picks the sector, keeps the state (Storage
  `fun/lucky_wheel`, written only by the server), counts days in UTC and in one transaction (`nk.multi_update`) writes
  the state, grants the reward and spends the paid token in the Nakama wallet. Wallet keys are the client token ids
  (`chips` → `chips`), so the client mirrors the wallet with `wallet.apply_server` without game code.
  - Server: copy `fun/lucky_wheel/core.lua` and `fun/lucky_wheel/nakama.lua` into the Nakama modules, either keeping
    the folders (`modules/fun/lucky_wheel/`, Nakama maps subfolders to `require("fun.lucky_wheel.core")`) or flat as
    `fun_lucky_wheel_core.lua` and `fun_lucky_wheel_nakama.lua` (deploys without subfolders); the archive is at
    `build/fun/<version>/` after `scripts/fun.sh --path`. In `main.lua`:
    `require("fun.lucky_wheel.nakama").register({ config = ..., is_dev = ... })` (flat: `fun_lucky_wheel_nakama`) —
    `config` is a table or
    `function(context, user_id)` (cohorts) with the fields above plus `iap_sectors`; optional `rpc_prefix`
    (`lucky_wheel`), `collection`/`key` (`fun`/`lucky_wheel`), `spin_token` (`wheel_spin`), `day_offset_sec`
    (0 = midnight UTC), `on_spin(context, user_id, result)`. RPC: `lucky_wheel_state {}` and
    `lucky_wheel_spin { spin_type, sector? }` → `{ result, config, state, reset_in, wallet }` (weights are not sent),
    errors — `FAILED_PRECONDITION` with `done` / `wrong_type` / `no_token` / `disabled` / `no_sector`;
    `lucky_wheel_reset` and `sector` (forced sector) only when `is_dev`. The paid token reaches the server wallet
    through the game's own purchase validation (the lot `sku` grants `spin_token`).
  - Client: before FUN init `lucky_wheel.set_server({ rpc = function(name, request, callback) ... end })` — the
    game's RPC call, `callback(response)` or `callback(nil, { message, code })`; optional `on_wallet(wallet,
    visual_later)` instead of `wallet.apply_server`. After login the game calls `lucky_wheel.refresh()`. A spin is
    asynchronous: `is_waiting()` is true until the reply, `on_spin` comes with it; without a connection
    `get_spin_status()` is `offline` and `on_unavailable("offline")` fires. The gamedata section is optional (only
    `placement`, `sku`, `spin_token`).

- When the wheel opens for the player is up to the game: `lucky_wheel.set_unlock_condition(function(config) ... end)`
  before FUN init (any extra config field, e.g. `unlock_after_level`, is passed through). Without it the wheel is
  open as soon as `is_enabled`.
- API for the window: `get_sectors()`, `get_spin_status()` (`STATUS`: ready / done / no_ad / no_price / locked /
  offline), `get_next_spin_type()` (`SPIN`: free / rewarded / iap), `request_spin()`, `get_spins_used/left/total()`,
  `get_paid_spins()`, `get_product()`, `is_waiting()` / `is_waiting_video()` (the window must not close while a video
  is shown), `set_window_open(is_open, source, spins)`, `set_spinning(bool)`, `take_autoshow()` (once a day while the
  free spin is unused), `get_seconds_to_reset()`, `is_loaded()`, `refresh(callback)`. Events: `on_changed` (redraw),
  `on_spin(result)`, `on_opened`, `on_closed`, `on_unavailable` (for the game's analytics). Cheats/tests:
  `reset_day(callback)`, `force_next_sector(index)`, `set_autoshow_enabled(bool)`; pure functions — `core`
  (`pick_sector`, `get_extra_value`, `is_jackpot_ready`, `is_new_day`, `spin`, `check_spin`, `get_sectors` …).

## Tests

`fun/autotest/` — test mode inside the real game (scenario runner, UI driver for monarch screens via a druid
widget, `expect`, `fake_store`, `analytics_spy`) and a mini unit-test runner (`fun.autotest.unit`). Build and run
(macOS, sound off, engine window doesn't take focus; Android via adb): `scripts/fun.sh test/run` —
see [tools/test/README.md](tools/test/README.md).

## Tools

Command-line tools for game projects (stores, ads, secrets, tests, fonts) live in `tools/`, outside
`include_dirs`, so they don't ship with the game. A project runs them through a copy of `tools/fun.sh`
as `scripts/fun.sh`, at the FUN version pinned in its `game.project`: see [tools/README.md](tools/README.md).

## Example

The repository is a runnable Defold project, like [druid](https://github.com/Insality/druid):
open `game.project` in the Defold editor and run it. Only `/fun` is exported as a library
(`[library] include_dirs`), `/example` stays in this repo.

`/example` is a minimal game built on FUN:

- `loader.collection` — bootstrap: splash → loading, loads `fun.collection` and `game.collection` via proxies,
  registers game modules (`level_manager`, `cohorts`, `iconfinder`) before `fun.init()`.
- `game.collection` — monarch screens (HUD, level, win, bank, settings, language, level chest, no ads,
  rate us, popups) and controllers (ads, iap, analytics, sound, save triggers, rate us).
- `modules/level_manager.lua` — stub of a game core: the level is completed with the "WIN" button,
  `LEVEL_WIN` drives the level chest, win rewards, interstitials and cohorts.
- `widgets/monarch_transition.lua` — screen transitions, declared in code in each screen's `init`:
  `transition:set(node, steps, neighbor_screen_id?)` (see `scenes/hud/hud.gui_script`).
- `assets/` — `gamedata.json`, `targets.json` (target `development` uses dummy ads and IAP providers,
  other targets contain placeholders only), localization.

