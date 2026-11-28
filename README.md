# AdminCommands_s2m

Admin commands for CS2 servers as one [Source2Mod](https://source2mod.net) SourcePawn plugin: kick, slay, slap, respawn, team and swap for players, map, rcon, cvar and exec for the server, who, and an admin menu with all of it — what SourceMod's basecommands, playercommands and adminmenu do, together. The plugin is `admin_commands` (`admin_commands.smx`).

## Install

Drop the release's `addons/source2mod` next to the other Source2Mod files:

- `plugins/admin_commands.smx`
- `translations/admin_commands.phrases.txt`

Then give your admins the permissions below in `addons/source2mod/configs/permissions.json` (Source2Mod's permissions, groups and immunity).

On the first start Source2Mod writes `addons/source2mod/configs/admin_commands/config.json`; a change to it is picked up while the server runs.

| Key | Default | |
|---|---|---|
| `Activity/Enabled` | `true` | tell everybody in chat what an admin did |
| `Activity/ShowNames` | `true` | name the admin in it; `false` shows `ADMIN` (the admin still sees their own name) |
| `Map/Delay` | `3` | seconds between "changing the map" in chat and the change |
| `Map/MenuList` | `admin` | the list of `configs/maplists.json` the admin menu offers; without it `default`, then `mapcycle.txt` |

## Commands

Each command is its name on the console and `!<name>` / `/<name>` in chat. The engine already has `kick`, `map`, `rcon`, `exec`, so on the console those are `sm_kick`, `sm_map`, `sm_rcon`, `sm_exec`; in chat they are `!kick` all the same (Source2Mod v1.0.70 or newer, which takes a chat command without its `sm_` prefix; an older core wants `!sm_kick`).

| Command | | Permission |
|---|---|---|
| `sm_kick <target> [reason]` | kick; the player finds the reason in their console | `admin.kick` |
| `slay <target>` | kill | `admin.slay` |
| `slap <target> [damage]` | push in a random direction, and damage (a slap that would kill, kills) | `admin.slap` |
| `respawn <target>` | bring back a dead player who is on a team | `admin.respawn` |
| `team <target> <t\|ct\|spec>` | move to a team (as `jointeam`: an alive player dies) | `admin.team` |
| `swap <target>` | T to CT and back, alive players stay alive | `admin.team` |
| `sm_map <map>` | change the map (a Workshop map too) | `admin.map` |
| `sm_rcon <command>` | run on the server console; a command's output comes back | `admin.rcon` |
| `cvar <cvar> [value]` | show or set a ConVar | `admin.cvar` |
| `sm_exec <file>` | run a cfg | `admin.config` |
| `who [target]` | user id, name, SteamID and immunity of everybody (or the target) | `admin.generic` |
| `admin` | the admin menu | `admin.generic` |

A target is the core's: `@all`, `@t`, `@ct`, `@spec`, `@alive`, `@dead`, `@bots`, `@humans`, `@me`, `@!me`, `@aim`, `#<userid>`, a SteamID, or part of a name. Immunity is the core's too: an admin cannot target someone of higher immunity. The server console may run everything.

A ConVar with `password` in its name, or one marked protected, needs `admin.rcon` to read or set, and its value never shows in chat or the log.

## The admin menu

`!admin` opens a center menu with what the admin may do: kick, slay, slap (with a damage step that stays open for the next slap), respawn, move to a team, change the map (from `Map/MenuList`) and restart the game (`admin.map`). Players the admin may not target are on the list, greyed out.

## Log

Every action is logged with the admin's SteamID, `rcon` lines included (those are not shown in chat).

## Build

Against the Source2Mod SDK (`SOURCE2MOD_SDK`), same as the other Source2Mod plugins:

```bash
export SOURCE2MOD_SDK=/path/to/source2mod-sdk
# CMake
cmake -S . -B build -G Ninja && cmake --build build
# AMBuild (what the CI uses)
mkdir build && cd build && python ../configure.py && ambuild
```

The include set and spcomp come from the SDK (`SPCOMP` overrides spcomp). The plugin lands in `build/addons/source2mod/plugins/admin_commands.smx`, the phrases next to it in `translations/`.

A line appended to `pushbuild.txt` on `main` makes the CI cut the next tag and publish the release (one archive: a `.smx` is the same on Linux and Windows).

## Translations

`translations/admin_commands.phrases.txt` has every language of the core's `configs/languages.cfg` — the 32 SourceMod shipped for CS:GO, English and Czech included — in that one file; the targeting errors come from the core's `common.phrases`. A language of your own goes next to them in each phrase; a phrase it lacks falls back to English.

## License

GPLv3, with the same linking exception as Source2Mod. See `LICENSE`.
