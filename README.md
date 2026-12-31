[![Loadout - GameSpice addon](https://raw.githubusercontent.com/gamespice-platform/loadout/main/docs/banner.png)](https://moddingcommunity.com/a/22-gs-loadout)

What a player takes into a match, as a small document a dedicated server can validate against a schema and the player's entitlements without loading any game content. Also items, slots, optional budgets, stores and deterministic world pickups.

Requires Godot 4.7+.

gs-loadout is a [GameSpice](https://gamespice.net) addon. It is MIT licensed, built with Claude Code, and has a headless suite in `examples/loadout_demo.tscn`. The games in [Zee's Games](https://zeesgames.com) are built on the GameSpice addons and run on live servers, and some of them keep their players' kits in it.

## In game

The choices on these screens are GameSpice Loadout documents. The screen itself is drawn by [GameSpice Menu](https://github.com/gamespice-platform/menu).

| ![five-slot loadout with a points budget](https://raw.githubusercontent.com/zees-games/game-fatal-contact/main/docs/screenshots/loadout_menu.jpg) | ![the hunter's three slots](https://raw.githubusercontent.com/zees-games/game-prop-hunt/main/docs/screenshots/loadout.png) |
| --- | --- |
| Fatal Contact: five-slot loadout with a points budget | Prop Hunt: the hunter's three slots |

## Install / Getting started

Copy `addons/gs_loadout/` and [GameSpice Core](https://github.com/gamespice-platform/core)'s `addons/gs_core/` into your project and enable both in **Project > Project Settings > Plugins**. gs-core and gs-save are the dependencies.

```bash
git clone https://github.com/gamespice-platform/loadout
cp -r loadout/addons/gs_loadout your-project/addons/   # then enable the plugin
```

## What it does

| Class | What it does |
| --- | --- |
| `GSItem` | One thing a player can be given, carry or wear into a match. |
| `GSItemCatalogue` | Every item a game knows about, by id. |
| `GSLoadout` | What a player is taking into a match, as a bounded document. |
| `GSLoadoutCommand` | The server half of a loadout menu: the `loadout` command a client's B key sends, the `loadout_menu` notice it answers with, and the three `mp_loadout_*` cvars a server owner sets. |
| `GSLoadoutConfig` | Everything configurable about loadouts. |
| `GSLoadoutEntitlements` | What one player is allowed to take. |
| `GSLoadoutInstantSwap` | The rule for handing a menu choice over at once instead of at the next spawn: shortly after spawning, with no enemy near, not having fired lately, and not more often than a cooldown. |
| `GSLoadoutKey` | What a loadout may be keyed by, and how that string is checked. |
| `GSLoadoutManager` | Loads, validates and saves what players take into a match. |
| `GSLoadoutNames` | What a player may call a saved loadout: shown to them, never interpreted. |
| `GSLoadoutRandom` | The "Random" entry of a loadout menu: a fresh set of items every time it is used, under the server owner's settings. |
| `GSLoadoutRules` | What a server owner lets players carry: whether they choose at all, which items each slot may hold, and the slots the server fills itself. |

## Use

```gdscript
# Server: what is this player spawning with?
var res := await loadouts.active_for(user_key)
for entry in loadouts.resolve(res.value):
    arsenal.give(weapon_for(entry["item"]), entry["arsenal_slot"])

# Server: a client sent us a new one.
var published := await loadouts.publish(user_key, submitted)
if not published.ok:
    GSLog.warn("game", "loadout refused: %s" % published.error)
```

## The idea

A loadout maps slot ids to item ids and nothing else: no scenes, meshes or weapon resources. A server receives one from an untrusted client and checks it against a `GSLoadoutSchema` and a `GSLoadoutEntitlements`, on a machine that may have none of the content installed.

## Parts

| Class | What it is |
| --- | --- |
| `GSItem` | One thing a player can take: kind, slots, tags, cost, weight, entitlement. |
| `GSItemCatalogue` | Every item by id, plus an optional client-side resolver that turns one into an asset. |
| `GSLoadoutSlot` | A position and what fits in it (kinds, required tags, forbidden tags). |
| `GSLoadoutSchema` | The slots and catalogue for a game mode. Point and weight budgets are off unless the game or `mp_loadout_budget` sets one. |
| `GSLoadout` | The document. JSON and wire serialisable, with an order-independent digest. |
| `GSLoadoutEntitlements` | What one player may take. Empty by default. |
| `GSLoadoutValidator` | `validate` for input from a client, `conform` for loading from a store. |
| `GSLoadoutStore` | Where loadouts live (memory and local JSON included). |
| `GSLoadoutManager` | Loading, caching, and the one method a client submission goes through. |
| `GSPickup`, `GSPickupField` | Items on the floor. Tick-driven, distance-tested, deterministic. |

## Two defaults worth knowing

- **Nobody owns everything.** Entitlements start empty and `entitlement_source` starts unset, so an unwired server allows only items marked `free`. That is loud and quickly fixed, where the opposite default would silently make every unlock free.
- **A schema change does not lock players out.** `conform` repairs a saved loadout on the way out of a store (retired items are removed, required slots refilled, then budgets trimmed). `validate` refuses on the way in from a client, because a server that repairs client input would accept anything.

Pickups are not `Area3D`s. Respawn timers count ticks and reach is a distance test, so a client can predict a pickup and the server can re-run it identically.

## Test

```bash
godot --headless --path . --import
godot --headless --path . res://examples/loadout_demo.tscn
```

The demo is the suite, runs offline and exits non-zero on failure.

## Used by

### Zee's Games

Zee's Games is a collection of games I made on GameSpice, for demonstration and for fun. They show what the platform can do, and they run on live servers you can join. Anybody can create games on GameSpice, and each addon is its own repository and can be used separately from the games and from the rest of GameSpice.

These games ship a copy of it:

- [Fatal Contact](https://zeesgames.com/fatal-contact)
- [Airdrift](https://zeesgames.com/airdrift) - the loadout document behind its arsenal
- [Playlot](https://zeesgames.com/playlot)
- [Hungario](https://zeesgames.com/hungario)
- [Zombie Zone](https://zeesgames.com/zombie-zone)
- [Prop Hunt](https://zeesgames.com/prop-hunt)

The whole collection is at [zeesgames.com](https://zeesgames.com).

## Documentation

- [`docs/design.md`](docs/design.md): GameSpice Loadout design.

## Status

GameSpice is still a big work in progress and in active development. A lot of it works, but it is not ready yet.

GameSpice and the games built on it are now over 1.5 million lines of code as a whole. There is a lot to it, and that is a big part of why things take time. It is developed by one person right now, [gamemann](https://github.com/gamemann).

Expect rough edges and breaking changes. No dates are promised. Report problems on the [issue tracker](https://github.com/gamespice-platform/loadout/issues).

## Licence

MIT. See [LICENSE](LICENSE).
