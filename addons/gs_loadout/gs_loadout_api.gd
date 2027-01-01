extends RefCounted

## GameSpice Loadout's API level. The rule for bumping it is on [GSAddonApi].
##
## LEVEL rises by one for anything a game could call that did not exist before. OLDEST is
## raised to LEVEL when something a game could have called is removed or changes meaning,
## because every pack built before that no longer compiles against this addon.

# 1: everything before this file existed (an absent file reads as 1).
# 2: a server owner's rules and the loadout menu's server half: GSLoadoutRules (parse, check,
#    permits, CVAR_MENU/CVAR_ALLOW/CVAR_FIXED); GSLoadoutManager.rules, set_rules(),
#    rules_changed, players_choose(), choices_for(), offer_for(); the optional `rules` argument
#    of GSLoadoutValidator.validate/conform and GSLoadoutSchema.choices_for,
#    GSLoadoutValidator.apply_fixed(); GSLoadoutCommand (the `loadout` command, the
#    `loadout_menu` notice, the mp_loadout_* cvars, closed_fn for a game's own reason).
# 3: site tokens and TMC data: GSLoadoutSiteSource verifies the token (public_key, audience, verifier,
#    verify_token, cloud_verify, from_config, points_of, loadout_of, rejected, refreshed, settings;
#    layered's config argument); GSLoadoutSiteSettings; GSLoadoutConfig site_* and site_key().
# 4: GSLoadoutSiteSource reads v2 tokens (signed unlock ids, TOKEN_VERSION 2, OLDEST_TOKEN_VERSION),
#    purchase(), ingest(), ensure(), mark_stale(); unsigned_grants
#    and GSLoadoutConfig.site_unsigned_grants now default to false.
# 6: GSPickupField.reachers (one reach answer for a tick's takers) and static_pickups (table kept between refreshes).
# 5: GSPickupField.sweep_native (uses GSSimPickupReach from GameSpice Sim when present; same takes, same order).
# 7: GSLoadoutSiteSource.purchase() always refuses (CODE_UNSUPPORTED) and PURCHASE_PATH is gone: the site has no
#    purchase route for a server, the player's own client buys.
# 8: GSPickupField.tick_native (respawns due come from GSSimDeadlines when present; same respawns, same order).
# 9: GSPickupField.names_takers() and takers_in() (the players that may take something, off GSSimPlayerState's rows).
# 10: GSPickupField needs GameSpice Sim: sweep_grid, sweep_native and tick_native are gone, the reach table is read there.
# 11: GSPickupField's respawns and sweeps run in GameSpice Sim (API 382), which it needs from here on.
# 12: Gone with the move into GameSpice Sim (needs 1129): GSLoadout.write and read.
const LEVEL := 12
const OLDEST := 12
