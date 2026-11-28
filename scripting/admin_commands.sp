/**
 * vim: set ts=4 sw=4 tw=99 noet:
 * =============================================================================
 * AdminCommands_s2m
 * Copyright (C) 2026 Michal "Slynx (˙·٠● S l y n x ●٠·˙)" Přikryl.
 * =============================================================================
 *
 * This program is free software; you can redistribute it and/or modify it under
 * the terms of the GNU General Public License, version 3.0, as published by the
 * Free Software Foundation.
 *
 * This program is distributed in the hope that it will be useful, but WITHOUT
 * ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS
 * FOR A PARTICULAR PURPOSE.  See the GNU General Public License for more
 * details.
 *
 * You should have received a copy of the GNU General Public License along with
 * this program.  If not, see <http://www.gnu.org/licenses/>.
 *
 * As a special exception, Michal "Slynx (˙·٠● S l y n x ●٠·˙)" Přikryl gives
 * you permission to link the code of this program (as well as its derivative
 * works) to "Counter-Strike 2," "Source 2," "Steam," and any Game MODs or
 * server software running on software by Valve Corporation. You must obey the
 * GNU General Public License in all respects for all other code used.
 *
 * Additionally, this exception applies to all derivative works unless
 * otherwise stated in LICENSE.txt.
 *
 * Authors:
 *   - Michal "Slynx (˙·٠● S l y n x ●٠·˙)" Přikryl
 *
 * Project: AdminCommands_s2m
 */

/*
 * Admin commands on Source2Mod, in SourcePawn: what SourceMod's basecommands,
 * playercommands and adminmenu do, in one plugin.
 *
 *   kick, slay, slap, respawn, team, swap -> players, picked with the core's
 *                                            targeting (@all, @ct, #userid,
 *                                            part of a name, ...) and its
 *                                            immunity
 *   map, rcon, cvar, exec                 -> the server
 *   who                                   -> who is on, with SteamID and immunity
 *   admin                                 -> all of the above as a center menu
 *
 * Each command is sm_<name> on the console (SourceMod's names, so admins and
 * scripts keep them) and !<name> / /<name> in chat. A name the engine has
 * free (slap, who, ...) is also a console command without the prefix; one it
 * owns (kick, map, exec) stays the engine's on the console.
 *
 * Who may run what comes from the core's permissions (configs/permissions.json):
 * admin.kick, admin.slay, admin.slap, admin.respawn, admin.team, admin.map,
 * admin.rcon, admin.cvar, admin.config and admin.generic. What an admin did is
 * shown in chat (the config's Activity) and logged.
 */

#include <source2mod/api>

// Generated from plugin-metadata.json by tools/version_gen.py.
#include "version_gen"

#pragma semicolon 1
#pragma newdecls required

public Plugin myinfo =
{
	name = PLUGIN_DISPLAY_NAME,
	author = PLUGIN_AUTHOR,
	description = PLUGIN_DESCRIPTION,
	version = PLUGIN_FULL_VERSION,
	url = PLUGIN_URL
};

#define MAX_PLAYERS 64
#define MAX_NAME_LENGTH 128

// What the admin menu offers to slap with.
int g_SlapDamages[] = { 0, 1, 5, 10, 20, 50, 99 };

#define PERM_GENERIC "admin.generic"
#define PERM_KICK    "admin.kick"
#define PERM_SLAY    "admin.slay"
#define PERM_SLAP    "admin.slap"
#define PERM_RESPAWN "admin.respawn"
#define PERM_TEAM    "admin.team"
#define PERM_MAP     "admin.map"
#define PERM_RCON    "admin.rcon"
#define PERM_CVAR    "admin.cvar"
#define PERM_CONFIG  "admin.config"

// What the admin menu does with the player picked in it.
enum AdminAction
{
	Admin_None = 0,
	Admin_Kick,
	Admin_Slay,
	Admin_Slap,
	Admin_Respawn,
	Admin_Team,
	Admin_Map,
	Admin_Restart
};

// The step of the admin menu a player is on; each step is a menu of its own,
// opened on the next frame (see OpenStep).
enum MenuStep
{
	Step_Main = 0,
	Step_Players,
	Step_SlapDamage,
	Step_Team,
	Step_Maps
};

/* ============================================================================
 *   Config (configs/admin_commands/config.json)
 * ========================================================================== */

enum struct Settings
{
	bool activityEnabled;
	bool activityNames;     // the admin's name in chat, else "ADMIN"
	int mapDelay;           // seconds between "changing map" and the change
	char mapList[64];       // the list of maplists.json the menu offers
}

Settings g_Settings;

/* ============================================================================
 *   State
 * ========================================================================== */

// Where each player is in the admin menu. The target is kept as a user id:
// the slot may change hands before the next step.
enum struct MenuState
{
	MenuStep step;
	AdminAction action;
	int targetUserId;
}

MenuState g_Menu[MAX_PLAYERS];

// The map an admin asked for, changed to when the delay is over. A second
// sm_map in the meantime only replaces it: the first timer changes to it.
char g_PendingMap[PLATFORM_MAX_PATH];

ArrayList g_MenuMaps;

public void OnPluginStart()
{
	Source2ModTranslations.LoadPhraseFile("common.phrases");
	Source2ModTranslations.LoadPhraseFile("admin_commands.phrases");

	g_MenuMaps = new ArrayList(PLATFORM_MAX_PATH);

	RegisterConfig();

	RegisterAdminCommand("kick", Cmd_Kick, PERM_KICK);
	RegisterAdminCommand("slay", Cmd_Slay, PERM_SLAY);
	RegisterAdminCommand("slap", Cmd_Slap, PERM_SLAP);
	RegisterAdminCommand("respawn", Cmd_Respawn, PERM_RESPAWN);
	RegisterAdminCommand("team", Cmd_Team, PERM_TEAM);
	RegisterAdminCommand("swap", Cmd_Swap, PERM_TEAM);
	RegisterAdminCommand("map", Cmd_Map, PERM_MAP);
	RegisterAdminCommand("rcon", Cmd_Rcon, PERM_RCON);
	RegisterAdminCommand("cvar", Cmd_Cvar, PERM_CVAR);
	RegisterAdminCommand("exec", Cmd_Exec, PERM_CONFIG);
	RegisterAdminCommand("who", Cmd_Who, PERM_GENERIC);
	RegisterAdminCommand("admin", Cmd_Admin, PERM_GENERIC);
}

// sm_<name> is ours on the console and in chat. The bare name too, unless the
// engine (or another plugin) has it: then only "!name" and "/name" in chat
// reach us, and the console keeps the engine's command.
//
// A taken name goes through Cmd_ChatOnly. The core listens on the bare name of
// a chat listener as well (and RegisterConCommand on a taken name listens on
// that command), so the engine's own "exec" of every cfg, or "+map" at the
// start, would reach sm_exec / sm_map -- which run exec / the map change
// again. Cmd_ChatOnly drops everything that does not come from chat. The
// check takes hidden commands too (the engine's exec is one); a name of ours
// from before a reload is in the core's table and is reclaimed, not "taken".
void RegisterAdminCommand(const char[] name, Source2ModChatHandler handler, const char[] permission)
{
	char prefixed[64];
	Source2ModApi.Format(prefixed, sizeof(prefixed), "sm_%s", name);
	Source2ModCommands.RegisterConCommand(prefixed, handler, permission);

	if (IsOwnCommand(name) || !Source2ModCommands.Exists(name, true))
		Source2ModCommands.RegisterConCommand(name, handler, permission);
	else
		Source2ModCommands.RegisterChatListener(name, Cmd_ChatOnly, permission);
}

// "!kick" / "/kick" for a name the engine owns: the command of the same name
// without its trigger, from chat only.
public void Cmd_ChatOnly(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (!ctx.IsFromChat())
		return;

	char name[64];
	args.Arg(0, name, sizeof(name));
	int start = (name[0] == '!' || name[0] == '/') ? 1 : 0;

	if (Source2ModUtils.Equal(name[start], "kick", false))         Cmd_Kick(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "slay", false))    Cmd_Slay(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "slap", false))    Cmd_Slap(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "respawn", false)) Cmd_Respawn(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "team", false))    Cmd_Team(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "swap", false))    Cmd_Swap(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "map", false))     Cmd_Map(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "rcon", false))    Cmd_Rcon(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "cvar", false))    Cmd_Cvar(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "exec", false))    Cmd_Exec(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "who", false))     Cmd_Who(ctx, args, post);
	else if (Source2ModUtils.Equal(name[start], "admin", false))   Cmd_Admin(ctx, args, post);
}

// Ours from before a hot reload: the core keeps the ConCommand and hands it
// back; its help text says so ("Registered command: <name>").
bool IsOwnCommand(const char[] name)
{
	char help[128], expected[128];
	int flags[2];
	if (!Source2ModCommands.GetInfo(name, help, sizeof(help), flags))
		return false;
	Source2ModApi.Format(expected, sizeof(expected), "Registered command: %s", name);
	return Source2ModUtils.Equal(help, expected);
}

void RegisterConfig()
{
	Source2ModConfigDefaults defaults = new Source2ModConfigDefaults();
	defaults.AddBool("/Activity/Enabled", true, "Tell everybody in chat what an admin did");
	defaults.AddBool("/Activity/ShowNames", true, "Name the admin in it (false: \"ADMIN\")");
	defaults.AddInt("/Map/Delay", 3, "Seconds between \"changing map\" in chat and the change (sm_map)");
	defaults.AddString("/Map/MenuList", "admin", "The map list of configs/maplists.json the admin menu offers (a missing one falls back to \"default\", then mapcycle.txt)");

	// The handle lives as long as the plugin; OnConfig gets it on every reload.
	defaults.Register("config", OnConfig);
	delete defaults;
}

public void OnConfig(Source2ModConfig config, ConfigChange reason)
{
	g_Settings.activityEnabled = CfgBool(config, "/Activity/Enabled", true);
	g_Settings.activityNames = CfgBool(config, "/Activity/ShowNames", true);
	g_Settings.mapDelay = Clamp(CfgInt(config, "/Map/Delay", 3), 0, 30);

	ISource2ModJSONValue value = config.Find("/Map/MenuList");
	if (value != null)
		value.AsString(g_Settings.mapList, sizeof(g_Settings.mapList), "admin");
	else
		Source2ModUtils.Copy(g_Settings.mapList, sizeof(g_Settings.mapList), "admin");
}

// A setting the admin's file does not have comes from the defaults, but a
// value of the wrong type (a string for a number) still reads as `def`.
int CfgInt(Source2ModConfig config, const char[] pointer, int def)
{
	ISource2ModJSONValue value = config.Find(pointer);
	return value != null ? value.AsInt(def) : def;
}

bool CfgBool(Source2ModConfig config, const char[] pointer, bool def)
{
	ISource2ModJSONValue value = config.Find(pointer);
	return value != null ? value.AsBool(def) : def;
}

int Clamp(int value, int lo, int hi)
{
	return value < lo ? lo : (value > hi ? hi : value);
}

public void Source2Mod_OnLevelInit(const char[] mapName, const char[] mapEntities, const char[] oldLevel, const char[] landmarkName, bool loadGame, bool background)
{
	// A map change of an admin's that another change beat: nothing left to do
	// (its timer went with the map, TIMER_FLAG_NO_MAPCHANGE).
	g_PendingMap[0] = '\0';
}

/* ============================================================================
 *   Chat and console
 * ========================================================================== */

bool IsPlayer(int slot)
{
	return slot >= 0 && slot < MAX_PLAYERS && CCSPlayerController.FromSlot(CPlayerSlot(slot)) != NULL_ENTITY;
}

// One line in a player's chat, behind the plugin's prefix (the "Prefix"
// phrase, in green). The leading space keeps the client from dropping the
// first colour code.
void ChatTo(int slot, const char[] text)
{
	CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(slot));
	if (player == NULL_ENTITY || player.IsBot())
		return;
	char prefix[64], line[640];
	Source2ModTranslations.Translate("Prefix", CPlayerSlot(slot), prefix, sizeof(prefix));
	Source2ModApi.Format(line, sizeof(line), " %s%s%s %s", CHAT_GREEN, prefix, CHAT_DEFAULT, text);
	player.PrintToChat(line);
}

// The one who typed the command: in chat for a player, on the console for the
// server console.
void Reply(Source2ModCommandContext ctx, const char[] format, any ...)
{
	char text[512];
	CPlayerSlot slot = ctx.GetPlayerSlot();
	Source2ModTranslations.SetFormatTarget(slot);
	Source2ModApi.Format(text, sizeof(text), format, ...);
	Source2ModTranslations.SetFormatTarget(SOURCE2MOD_LANG_SERVER);

	if (!IsPlayer(slot.Get()))
		Source2ModCommands.ReplyToCommand(ctx, "%s", text);
	else
		ChatTo(slot.Get(), text);
}

// Long output (who, rcon) goes to the console of whoever asked: the server's,
// or the player's own console with a line in chat that it is there.
void ReplyConsole(Source2ModCommandContext ctx, const char[] text)
{
	int slot = ctx.GetPlayerSlot().Get();
	if (!IsPlayer(slot))
		Source2ModCommands.ReplyToCommand(ctx, "%s", text);
	else
		CCSPlayerController.FromSlot(CPlayerSlot(slot)).PrintToConsole(text);
}

void ReplySeeConsole(Source2ModCommandContext ctx)
{
	if (IsPlayer(ctx.GetPlayerSlot().Get()) && ctx.IsFromChat())
		Reply(ctx, "%t", "See Console");
}

void GetAdminName(int slot, char[] buffer, int maxlen)
{
	if (IsPlayer(slot))
		CCSPlayerController.FromSlot(CPlayerSlot(slot)).GetPlayerName(buffer, maxlen);
	else
		Source2ModUtils.Copy(buffer, maxlen, "Console");
}

void GetTargetName(int slot, char[] buffer, int maxlen)
{
	if (IsPlayer(slot))
		CCSPlayerController.FromSlot(CPlayerSlot(slot)).GetPlayerName(buffer, maxlen);
	else
		buffer[0] = '\0';
}

/**
 * What an admin did, in everybody's chat (each in their language) and in the
 * log. `target` is a player's name, or a phrase of common.phrases ("all
 * terrorists") when targetIsPhrase. The phrase takes the admin as {1}, the
 * target as {2} and `extra` as {3}.
 */
void ShowActivity(int admin, const char[] phrase, const char[] target, bool targetIsPhrase, const char[] extra = "")
{
	char adminName[MAX_NAME_LENGTH], shownAdmin[MAX_NAME_LENGTH], targetText[128], text[512];
	GetAdminName(admin, adminName, sizeof(adminName));

	if (g_Settings.activityEnabled)
	{
		for (int i = 0; i < MaxClients && i < MAX_PLAYERS; i++)
		{
			if (!IsPlayer(i))
				continue;

			if (targetIsPhrase)
				Source2ModTranslations.Translate(target, CPlayerSlot(i), targetText, sizeof(targetText));
			else
				Source2ModUtils.Copy(targetText, sizeof(targetText), target);

			// The admin always sees their own name.
			if (g_Settings.activityNames || i == admin)
				Source2ModUtils.Copy(shownAdmin, sizeof(shownAdmin), adminName);
			else
				Source2ModTranslations.Translate("Anonymous Admin", CPlayerSlot(i), shownAdmin, sizeof(shownAdmin));

			Source2ModTranslations.FormatPhrase(text, sizeof(text), CPlayerSlot(i), phrase, shownAdmin, targetText, extra);
			ChatTo(i, text);
		}
	}
	LogActivity(admin, phrase, target, targetIsPhrase, extra);
}

// The log only: in the server's language, with the admin's SteamID.
void LogActivity(int admin, const char[] phrase, const char[] target, bool targetIsPhrase, const char[] extra = "")
{
	char adminName[MAX_NAME_LENGTH], targetText[128], text[512];
	GetAdminName(admin, adminName, sizeof(adminName));
	if (targetIsPhrase)
		Source2ModTranslations.Translate(target, SOURCE2MOD_LANG_SERVER, targetText, sizeof(targetText));
	else
		Source2ModUtils.Copy(targetText, sizeof(targetText), target);
	Source2ModTranslations.FormatPhrase(text, sizeof(text), SOURCE2MOD_LANG_SERVER, phrase, adminName, targetText, extra);

	char steamId[32];
	if (IsPlayer(admin))
		Source2ModPermissions.GetPlayerSteamID(CPlayerSlot(admin), steamId, sizeof(steamId));
	else
		Source2ModUtils.Copy(steamId, sizeof(steamId), "console");
	Source2ModApi.Log("(%s) %s", steamId, text);
}

/* ============================================================================
 *   Targeting
 * ========================================================================== */

/**
 * The players `pattern` means for the caller, or the error in the caller's
 * reply. @return The number of players (0 on an error)
 */
int FindTargets(Source2ModCommandContext ctx, const char[] pattern, int flags, int targets[MAX_PLAYERS], char[] name, int nameLen, bool &nameIsPhrase)
{
	int count = Source2ModTargeting.ProcessTargetString(pattern, ctx.GetPlayerSlot(), flags, targets, MAX_PLAYERS, name, nameLen, nameIsPhrase);
	if (count <= 0)
	{
		char error[128];
		Source2ModTargeting.GetTargetErrorPhrase(count, error, sizeof(error));
		Reply(ctx, "%t", error);
		return 0;
	}
	return count;
}

/*
 * The arguments, split here rather than by the engine: its tokenizer breaks
 * at ':' as well, so a SteamID target ("STEAM_1:0:12345", "[U:1:24690]") or
 * "sm_rcon say a:b" would arrive in pieces. ArgS() is the line after the
 * command as it was typed; it is split on spaces, a "quoted" part kept whole.
 * Argument 1 is the first one.
 */

// Where argument `index` starts in `line` and how long it is; false when
// there are fewer.
bool FindArg(const char[] line, int index, int &start, int &length)
{
	int pos = 0, current = 0;
	while (line[pos] != '\0')
	{
		while (line[pos] == ' ' || line[pos] == '\t')
			pos++;
		if (line[pos] == '\0')
			break;

		current++;
		bool quoted = line[pos] == '"';
		int begin = quoted ? pos + 1 : pos;
		int end = begin;
		while (line[end] != '\0' && (quoted ? line[end] != '"' : (line[end] != ' ' && line[end] != '\t')))
			end++;

		if (current == index)
		{
			start = begin;
			length = end - begin;
			return true;
		}
		pos = (quoted && line[end] == '"') ? end + 1 : end;
	}
	return false;
}

int CountArgs(Source2ModCommandArgs args)
{
	char line[512];
	args.ArgS(line, sizeof(line));
	int count = 0, start, length;
	while (FindArg(line, count + 1, start, length))
		count++;
	return count;
}

void GetArg(Source2ModCommandArgs args, int index, char[] buffer, int maxlen)
{
	char line[512];
	args.ArgS(line, sizeof(line));
	int start, length;
	buffer[0] = '\0';
	if (!FindArg(line, index, start, length))
		return;
	int n = length < maxlen - 1 ? length : maxlen - 1;
	for (int i = 0; i < n; i++)
		buffer[i] = line[start + i];
	buffer[n] = '\0';
}

// Everything from argument `from` on, as typed ("kick #3 being rude", an
// rcon line with its colons and quotes).
void JoinArgs(Source2ModCommandArgs args, int from, char[] buffer, int maxlen)
{
	char line[512];
	args.ArgS(line, sizeof(line));
	int start, length;
	buffer[0] = '\0';
	if (!FindArg(line, from, start, length))
		return;
	// A quoted argument starts at its opening quote, kept as typed.
	if (start > 0 && line[start - 1] == '"')
		start--;
	Source2ModUtils.Copy(buffer, maxlen, line[start]);
}

// A value or reason: one argument without its quotes ("sm_cvar hostname
// "My server"" sets My server), or the rest of the line as typed.
void RestArgs(Source2ModCommandArgs args, int from, char[] buffer, int maxlen)
{
	if (CountArgs(args) == from)
		GetArg(args, from, buffer, maxlen);
	else
		JoinArgs(args, from, buffer, maxlen);
}

/* ============================================================================
 *   What is done to a player (the commands and the menu share these)
 * ========================================================================== */

void DoKick(int admin, int target, const char[] reason)
{
	CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(target));
	if (player == NULL_ENTITY)
		return;

	// CS2 shows a kicked player its own text, not ours: the reason goes to
	// their console first, where they can still read it.
	char adminName[MAX_NAME_LENGTH], line[512];
	GetAdminName(admin, adminName, sizeof(adminName));
	if (!g_Settings.activityNames && IsPlayer(admin))
		Source2ModTranslations.Translate("Anonymous Admin", CPlayerSlot(target), adminName, sizeof(adminName));
	if (reason[0] != '\0')
		Source2ModTranslations.FormatPhrase(line, sizeof(line), CPlayerSlot(target), "Kicked Reason", adminName, reason);
	else
		Source2ModTranslations.FormatPhrase(line, sizeof(line), CPlayerSlot(target), "Kicked No Reason", adminName);
	if (!player.IsBot())
		player.PrintToConsole(line);

	Source2ModClients.Kick(CPlayerSlot(target), "Kicked by %s: %s", adminName, reason[0] != '\0' ? reason : "no reason");
}

bool DoSlay(int target)
{
	CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(target));
	if (player == NULL_ENTITY)
		return false;
	CCSPlayerPawn pawn = player.GetPlayerPawn();
	if (pawn == NULL_ENTITY || !pawn.IsAlive())
		return false;
	pawn.CommitSuicide(false, true);
	return true;
}

// Damage off the health (a slap that would kill, kills), and a push in a
// random direction, up and to the side.
bool DoSlap(int target, int damage)
{
	CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(target));
	if (player == NULL_ENTITY)
		return false;
	CCSPlayerPawn pawn = player.GetPlayerPawn();
	if (pawn == NULL_ENTITY || !pawn.IsAlive())
		return false;

	// Real damage through the game (armor, the kill feed, a death that
	// counts); the game's TakeDamage wants an attacker with a pawn, so the
	// slapped player is their own.
	if (damage > 0)
	{
		player.TakeDamage(player, damage, DMG_GENERIC);
		if (!pawn.IsAlive())
			return true;
	}

	float velocity[3];
	pawn.GetAbsVelocity(velocity);
	velocity[0] += float(Source2ModMath.RandomInt(50, 180) * (Source2ModMath.RandomInt(0, 1) == 1 ? 1 : -1));
	velocity[1] += float(Source2ModMath.RandomInt(50, 180) * (Source2ModMath.RandomInt(0, 1) == 1 ? 1 : -1));
	velocity[2] += float(Source2ModMath.RandomInt(100, 200));
	pawn.Teleport(NULL_VECTOR, NULL_VECTOR, velocity);
	return true;
}

// Only a dead player on a team: a spectator has nowhere to spawn.
bool DoRespawn(int target)
{
	CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(target));
	if (player == NULL_ENTITY)
		return false;
	int team = player.GetTeam();
	if (team != CS_TEAM_T && team != CS_TEAM_CT)
		return false;
	CCSPlayerPawn pawn = player.GetPlayerPawn();
	if (pawn != NULL_ENTITY && pawn.IsAlive())
		return false;
	player.Respawn();
	return true;
}

// The game's own team change (jointeam): an alive player dies on the way.
bool DoTeam(int target, int team)
{
	CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(target));
	if (player == NULL_ENTITY || player.GetTeam() == team)
		return false;
	player.ChangeTeam(team);
	return true;
}

// "t", "ct", "spec" (and 2, 3, 1); -1 for anything else.
int ParseTeam(const char[] text)
{
	if (Source2ModUtils.Equal(text, "t", false) || Source2ModUtils.Equal(text, "2", false) || Source2ModUtils.Equal(text, "terrorist", false))
		return CS_TEAM_T;
	if (Source2ModUtils.Equal(text, "ct", false) || Source2ModUtils.Equal(text, "3", false))
		return CS_TEAM_CT;
	if (Source2ModUtils.Equal(text, "spec", false) || Source2ModUtils.Equal(text, "s", false) || Source2ModUtils.Equal(text, "1", false) || Source2ModUtils.Equal(text, "spectator", false))
		return CS_TEAM_SPECTATOR;
	return -1;
}

/* ============================================================================
 *   Player commands
 * ========================================================================== */

public void Cmd_Kick(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Kick Usage");
		return;
	}
	char pattern[128], reason[256], name[128];
	GetArg(args, 1, pattern, sizeof(pattern));
	RestArgs(args, 2, reason, sizeof(reason));

	int targets[MAX_PLAYERS];
	bool isPhrase;
	int count = FindTargets(ctx, pattern, Target_Connected, targets, name, sizeof(name), isPhrase);
	if (count == 0)
		return;

	int admin = ctx.GetPlayerSlot().Get();
	for (int i = 0; i < count; i++)
		DoKick(admin, targets[i], reason);

	if (reason[0] != '\0')
		ShowActivity(admin, "Activity Kicked Reason", name, isPhrase, reason);
	else
		ShowActivity(admin, "Activity Kicked", name, isPhrase);
}

public void Cmd_Slay(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Slay Usage");
		return;
	}
	char pattern[128], name[128];
	GetArg(args, 1, pattern, sizeof(pattern));

	int targets[MAX_PLAYERS];
	bool isPhrase;
	int count = FindTargets(ctx, pattern, Target_Alive, targets, name, sizeof(name), isPhrase);
	if (count == 0)
		return;

	for (int i = 0; i < count; i++)
		DoSlay(targets[i]);
	ShowActivity(ctx.GetPlayerSlot().Get(), "Activity Slayed", name, isPhrase);
}

public void Cmd_Slap(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Slap Usage");
		return;
	}
	char pattern[128], name[128], arg[16];
	GetArg(args, 1, pattern, sizeof(pattern));
	int damage = 0;
	if (CountArgs(args) > 1)
	{
		GetArg(args, 2, arg, sizeof(arg));
		damage = Clamp(Source2ModUtils.StringToInt(arg), 0, 10000);
	}

	int targets[MAX_PLAYERS];
	bool isPhrase;
	int count = FindTargets(ctx, pattern, Target_Alive, targets, name, sizeof(name), isPhrase);
	if (count == 0)
		return;

	for (int i = 0; i < count; i++)
		DoSlap(targets[i], damage);

	Source2ModUtils.IntToString(damage, arg, sizeof(arg));
	ShowActivity(ctx.GetPlayerSlot().Get(), "Activity Slapped", name, isPhrase, arg);
}

public void Cmd_Respawn(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Respawn Usage");
		return;
	}
	char pattern[128], name[128];
	GetArg(args, 1, pattern, sizeof(pattern));

	int targets[MAX_PLAYERS];
	bool isPhrase;
	int count = FindTargets(ctx, pattern, Target_Dead, targets, name, sizeof(name), isPhrase);
	if (count == 0)
		return;

	int done = 0;
	for (int i = 0; i < count; i++)
		if (DoRespawn(targets[i]))
			done++;
	if (done == 0)
	{
		Reply(ctx, "%t", "Respawn Nobody");
		return;
	}
	ShowActivity(ctx.GetPlayerSlot().Get(), "Activity Respawned", name, isPhrase);
}

public void Cmd_Team(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 2)
	{
		Reply(ctx, "%t", "Team Usage");
		return;
	}
	char pattern[128], name[128], arg[16];
	GetArg(args, 1, pattern, sizeof(pattern));
	GetArg(args, 2, arg, sizeof(arg));
	int team = ParseTeam(arg);
	if (team == -1)
	{
		Reply(ctx, "%t", "Team Usage");
		return;
	}

	int targets[MAX_PLAYERS];
	bool isPhrase;
	int count = FindTargets(ctx, pattern, 0, targets, name, sizeof(name), isPhrase);
	if (count == 0)
		return;

	for (int i = 0; i < count; i++)
		DoTeam(targets[i], team);

	TeamActivity(ctx.GetPlayerSlot().Get(), name, isPhrase, team);
}

// The team goes into the activity as text of each reader's language, so it is
// one phrase per team ("Activity Team T") rather than {3}.
void TeamActivity(int admin, const char[] name, bool isPhrase, int team)
{
	ShowActivity(admin, team == CS_TEAM_T ? "Activity Team T" : (team == CS_TEAM_CT ? "Activity Team CT" : "Activity Team Spectator"), name, isPhrase);
}

// To the other team: T and CT swap, a spectator stays where they are.
public void Cmd_Swap(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Swap Usage");
		return;
	}
	char pattern[128], name[128];
	GetArg(args, 1, pattern, sizeof(pattern));

	int targets[MAX_PLAYERS];
	bool isPhrase;
	int count = FindTargets(ctx, pattern, 0, targets, name, sizeof(name), isPhrase);
	if (count == 0)
		return;

	int done = 0;
	for (int i = 0; i < count; i++)
	{
		CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(targets[i]));
		int team = player.GetTeam();
		if (team == CS_TEAM_T || team == CS_TEAM_CT)
		{
			player.SwitchTeam(team == CS_TEAM_T ? CS_TEAM_CT : CS_TEAM_T);
			done++;
		}
	}
	if (done == 0)
	{
		Reply(ctx, "%t", "Swap Nobody");
		return;
	}
	ShowActivity(ctx.GetPlayerSlot().Get(), "Activity Swapped", name, isPhrase);
}

/* ============================================================================
 *   Server commands
 * ========================================================================== */

public void Cmd_Map(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Map Usage");
		return;
	}
	char typed[PLATFORM_MAX_PATH], found[PLATFORM_MAX_PATH];
	GetArg(args, 1, typed, sizeof(typed));
	if (Source2ModMaps.FindMap(typed, found, sizeof(found)) == FindMap_NotFound)
	{
		Reply(ctx, "%t", "Map Not Found", typed);
		return;
	}
	ChangeMap(ctx.GetPlayerSlot().Get(), typed);
}

// The map as the admin wrote it: ChangeLevel resolves a Workshop id itself.
void ChangeMap(int admin, const char[] map)
{
	ShowActivity(admin, "Activity Map", map, false);
	Source2ModUtils.Copy(g_PendingMap, sizeof(g_PendingMap), map);

	if (g_Settings.mapDelay <= 0)
		Timer_ChangeMap(0);
	else
		Source2ModScheduler.AddTimer(float(g_Settings.mapDelay), Timer_ChangeMap, 0, TIMER_FLAG_NO_MAPCHANGE);
}

public void Timer_ChangeMap(any data)
{
	if (g_PendingMap[0] != '\0' && !Source2ModMaps.ChangeLevel(g_PendingMap, "AdminCommands: sm_map"))
		Source2ModApi.LogError("Could not change the map to %s", g_PendingMap);
	g_PendingMap[0] = '\0';
}

// A console command runs as the server's and its output comes back; anything
// else (a ConVar, "cvar value") is handed to the server console as it is.
public void Cmd_Rcon(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Rcon Usage");
		return;
	}
	char line[512], command[128];
	JoinArgs(args, 1, line, sizeof(line));
	GetArg(args, 1, command, sizeof(command));

	int admin = ctx.GetPlayerSlot().Get();
	// Logged, never shown: the line may hold anything.
	LogActivity(admin, "Log Rcon", line, false);

	if (Source2ModCommands.Exists(command, true))
	{
		char output[4096];
		Source2ModEngine.ServerCommandEx(output, sizeof(output), "%s", line);
		ReplyConsole(ctx, output[0] != '\0' ? output : "(no output)");
		ReplySeeConsole(ctx);
	}
	else
	{
		Source2ModEngine.ServerCommand("%s", line);
		Reply(ctx, "%t", "Rcon Sent", line);
	}
}

// A ConVar that holds a password: shown and set only with admin.rcon, and its
// value never goes into chat or the log.
bool IsProtectedConVar(ConVar convar, const char[] name)
{
	return (convar.Flags & FCVAR_PROTECTED) != 0 || Source2ModUtils.Find(name, "password", false) != -1;
}

public void Cmd_Cvar(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Cvar Usage");
		return;
	}
	char name[128], value[256];
	GetArg(args, 1, name, sizeof(name));

	ConVar convar = CConVarRef.Find(name);
	if (convar == null)
	{
		Reply(ctx, "%t", "Cvar Not Found", name);
		return;
	}

	int admin = ctx.GetPlayerSlot().Get();
	bool protect = IsProtectedConVar(convar, name);
	if (protect && IsPlayer(admin) && !Source2ModPermissions.PlayerHasPermission(CPlayerSlot(admin), PERM_RCON))
	{
		Reply(ctx, "%t", "Cvar Protected", name);
		return;
	}

	if (CountArgs(args) < 2)
	{
		convar.GetString(value, sizeof(value));
		Reply(ctx, "%t", "Cvar Value", name, value);
		return;
	}

	RestArgs(args, 2, value, sizeof(value));
	convar.SetString(value);
	ShowActivity(admin, "Activity Cvar", name, false, protect ? "***" : value);
}

public void Cmd_Exec(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	if (CountArgs(args) < 1)
	{
		Reply(ctx, "%t", "Exec Usage");
		return;
	}
	char file[PLATFORM_MAX_PATH];
	GetArg(args, 1, file, sizeof(file));
	// One file name, no second command smuggled in behind it.
	if (Source2ModUtils.Find(file, ";") != -1 || Source2ModUtils.Find(file, "\"") != -1)
	{
		Reply(ctx, "%t", "Exec Usage");
		return;
	}
	Source2ModEngine.ServerCommand("exec \"%s\"", file);
	ShowActivity(ctx.GetPlayerSlot().Get(), "Activity Exec", file, false);
}

// Everybody on the server: user id, name, SteamID, immunity, bot / connecting.
public void Cmd_Who(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	int targets[MAX_PLAYERS];
	int count = 0;
	if (CountArgs(args) > 0)
	{
		char pattern[128], name[128];
		bool isPhrase;
		GetArg(args, 1, pattern, sizeof(pattern));
		count = Source2ModTargeting.ProcessTargetString(pattern, ctx.GetPlayerSlot(), Target_Connected | Target_NoImmunity, targets, MAX_PLAYERS, name, sizeof(name), isPhrase);
		if (count <= 0)
		{
			char error[128];
			Source2ModTargeting.GetTargetErrorPhrase(count, error, sizeof(error));
			Reply(ctx, "%t", error);
			return;
		}
	}
	else
	{
		for (int i = 0; i < MaxClients && i < MAX_PLAYERS; i++)
			if (Source2ModClients.IsConnected(CPlayerSlot(i)))
				targets[count++] = i;
	}

	char line[256], name[MAX_NAME_LENGTH], steamId[32], state[16];
	Source2ModApi.Format(line, sizeof(line), "%-6s %-32s %-20s %-8s %s", "#", "name", "steamid", "immunity", "");
	ReplyConsole(ctx, line);
	for (int i = 0; i < count; i++)
	{
		CPlayerSlot slot = CPlayerSlot(targets[i]);
		CServerSideClient client = CServerSideClient(slot);
		client.GetName(name, sizeof(name));
		state[0] = '\0';
		int immunity = 0;
		if (client.IsFakePlayer)
		{
			Source2ModUtils.Copy(steamId, sizeof(steamId), "BOT");
		}
		else
		{
			client.GetSteamID(steamId, sizeof(steamId));
			immunity = Source2ModPermissions.GetImmunity(steamId);
			if (!client.IsActive())
				Source2ModUtils.Copy(state, sizeof(state), "connecting");
			else if (!client.IsFullyAuthenticated)
				Source2ModUtils.Copy(state, sizeof(state), "unauthed");
		}
		Source2ModApi.Format(line, sizeof(line), "%-6d %-32s %-20s %-8d %s", client.UserId, name, steamId, immunity, state);
		ReplyConsole(ctx, line);
	}
	ReplySeeConsole(ctx);
}

/* ============================================================================
 *   The admin menu
 * ========================================================================== */

public void Cmd_Admin(Source2ModCommandContext ctx, Source2ModCommandArgs args, bool post)
{
	int slot = ctx.GetPlayerSlot().Get();
	if (!IsPlayer(slot))
	{
		Reply(ctx, "%t", "Players Only");
		return;
	}
	g_Menu[slot].step = Step_Main;
	g_Menu[slot].action = Admin_None;
	g_Menu[slot].targetUserId = -1;
	OpenStep(slot);
}

bool Can(int slot, const char[] permission)
{
	return Source2ModPermissions.PlayerHasPermission(CPlayerSlot(slot), permission);
}

// The next step opens on the next frame: the menu that was picked in is still
// running its handler now.
void NextStep(int slot, MenuStep step)
{
	g_Menu[slot].step = step;
	Source2ModScheduler.NextFrame(Task_OpenStep, Source2ModClients.GetUserId(CPlayerSlot(slot)));
}

public void Task_OpenStep(any userId)
{
	CPlayerSlot slot = Source2ModClients.FromUserId(userId);
	if (slot.Get() >= 0 && IsPlayer(slot.Get()))
		OpenStep(slot.Get());
}

// A new menu for every step, the player's own: it goes when they are done
// with it (Menu_End).
CenterHtmlMenu NewMenu(int slot, const char[] titlePhrase)
{
	char title[128];
	Source2ModTranslations.FormatPhrase(title, sizeof(title), CPlayerSlot(slot), titlePhrase);
	CenterHtmlMenu menu = new CenterHtmlMenu(title);
	menu.PostSelect = PostSelect_Close;
	menu.OnEnd(Menu_End);
	return menu;
}

public void Menu_End(CCSPlayerController player, CenterHtmlMenu menu, CenterHtmlMenuEnd reason)
{
	delete menu;
}

void AddOption(CenterHtmlMenu menu, int slot, const char[] phrase, CenterHtmlMenuHandler handler, any data, bool disabled = false)
{
	char text[128];
	Source2ModTranslations.FormatPhrase(text, sizeof(text), CPlayerSlot(slot), phrase);
	menu.AddMenuOption(text, handler, data, disabled);
}

void OpenStep(int slot)
{
	CenterHtmlMenu menu;
	switch (g_Menu[slot].step)
	{
		case Step_Main: menu = BuildMainMenu(slot);
		case Step_Players: menu = BuildPlayersMenu(slot);
		case Step_SlapDamage: menu = BuildSlapMenu(slot);
		case Step_Team: menu = BuildTeamMenu(slot);
		case Step_Maps: menu = BuildMapsMenu(slot);
	}
	if (menu == null)
		return;
	Source2ModMenus.OpenCenterHtmlMenu(CCSPlayerController.FromSlot(CPlayerSlot(slot)), menu);
}

// Only what the admin may do: an option without the permission is not shown.
CenterHtmlMenu BuildMainMenu(int slot)
{
	CenterHtmlMenu menu = NewMenu(slot, "Menu Title");
	if (Can(slot, PERM_KICK))    AddOption(menu, slot, "Menu Kick", Menu_Main, Admin_Kick);
	if (Can(slot, PERM_SLAY))    AddOption(menu, slot, "Menu Slay", Menu_Main, Admin_Slay);
	if (Can(slot, PERM_SLAP))    AddOption(menu, slot, "Menu Slap", Menu_Main, Admin_Slap);
	if (Can(slot, PERM_RESPAWN)) AddOption(menu, slot, "Menu Respawn", Menu_Main, Admin_Respawn);
	if (Can(slot, PERM_TEAM))    AddOption(menu, slot, "Menu Team", Menu_Main, Admin_Team);
	if (Can(slot, PERM_MAP))
	{
		AddOption(menu, slot, "Menu Map", Menu_Main, Admin_Map);
		AddOption(menu, slot, "Menu Restart", Menu_Main, Admin_Restart);
	}
	if (menu.OptionCount() == 0)
		AddOption(menu, slot, "Menu Nothing", Menu_Main, Admin_None, true);
	return menu;
}

public void Menu_Main(CCSPlayerController player, CenterHtmlMenu menu, int option, any data)
{
	int slot = player.GetSlot();
	AdminAction action = view_as<AdminAction>(data);
	g_Menu[slot].action = action;
	switch (action)
	{
		case Admin_Map:
			NextStep(slot, Step_Maps);
		case Admin_Restart:
		{
			if (!Can(slot, PERM_MAP))
				return;
			Source2ModEngine.ServerCommand("mp_restartgame 1");
			ShowActivity(slot, "Activity Restart", "", false);
		}
		case Admin_None:
			return;
		default:
			NextStep(slot, Step_Players);
	}
}

// Whether the target fits what the admin is about to do with them.
bool FitsAction(int target, AdminAction action)
{
	CCSPlayerController player = CCSPlayerController.FromSlot(CPlayerSlot(target));
	if (player == NULL_ENTITY)
		return false;
	CCSPlayerPawn pawn = player.GetPlayerPawn();
	bool alive = pawn != NULL_ENTITY && pawn.IsAlive();
	int team = player.GetTeam();
	switch (action)
	{
		case Admin_Slay, Admin_Slap: return alive;
		case Admin_Respawn: return !alive && (team == CS_TEAM_T || team == CS_TEAM_CT);
	}
	return true;
}

CenterHtmlMenu BuildPlayersMenu(int slot)
{
	CenterHtmlMenu menu = NewMenu(slot, "Menu Pick Player");
	char name[MAX_NAME_LENGTH];
	for (int i = 0; i < MaxClients && i < MAX_PLAYERS; i++)
	{
		if (!IsPlayer(i) || !Source2ModClients.IsInGame(CPlayerSlot(i)))
			continue;
		if (!FitsAction(i, g_Menu[slot].action))
			continue;
		CCSPlayerController.FromSlot(CPlayerSlot(i)).GetPlayerName(name, sizeof(name));
		// Somebody the admin may not target stays on the list, greyed out.
		bool immune = i != slot && !Source2ModPermissions.CanTarget(CPlayerSlot(slot), CPlayerSlot(i));
		menu.AddMenuOption(name, Menu_Player, Source2ModClients.GetUserId(CPlayerSlot(i)), immune);
	}
	if (menu.OptionCount() == 0)
		AddOption(menu, slot, "Menu No Players", Menu_Player, -1, true);
	return menu;
}

// The player picked in the menu, if they are still there and still fit.
int MenuTarget(int slot)
{
	CPlayerSlot target = Source2ModClients.FromUserId(g_Menu[slot].targetUserId);
	if (target.Get() < 0 || !IsPlayer(target.Get()))
	{
		PrintTo(slot, "%t", "Player no longer available");
		return -1;
	}
	if (target.Get() != slot && !Source2ModPermissions.CanTarget(CPlayerSlot(slot), target))
	{
		PrintTo(slot, "%t", "Unable to target");
		return -1;
	}
	return target.Get();
}

void PrintTo(int slot, const char[] format, any ...)
{
	char text[512];
	Source2ModTranslations.SetFormatTarget(CPlayerSlot(slot));
	Source2ModApi.Format(text, sizeof(text), format, ...);
	Source2ModTranslations.SetFormatTarget(SOURCE2MOD_LANG_SERVER);
	ChatTo(slot, text);
}

public void Menu_Player(CCSPlayerController player, CenterHtmlMenu menu, int option, any data)
{
	int slot = player.GetSlot();
	g_Menu[slot].targetUserId = data;
	switch (g_Menu[slot].action)
	{
		case Admin_Slap: NextStep(slot, Step_SlapDamage);
		case Admin_Team: NextStep(slot, Step_Team);
		default: RunMenuAction(slot, 0);
	}
}

// The permission is checked again: it may have gone while the menu was open.
void RunMenuAction(int slot, int value)
{
	int target = MenuTarget(slot);
	if (target == -1)
		return;

	char name[MAX_NAME_LENGTH], extra[16];
	GetTargetName(target, name, sizeof(name));
	switch (g_Menu[slot].action)
	{
		case Admin_Kick:
		{
			if (!Can(slot, PERM_KICK))
				return;
			DoKick(slot, target, "");
			ShowActivity(slot, "Activity Kicked", name, false);
		}
		case Admin_Slay:
		{
			if (Can(slot, PERM_SLAY) && DoSlay(target))
				ShowActivity(slot, "Activity Slayed", name, false);
		}
		case Admin_Slap:
		{
			if (Can(slot, PERM_SLAP) && DoSlap(target, value))
			{
				Source2ModUtils.IntToString(value, extra, sizeof(extra));
				ShowActivity(slot, "Activity Slapped", name, false, extra);
			}
			// Slap again: the same menu stays for the next one.
			NextStep(slot, Step_SlapDamage);
		}
		case Admin_Respawn:
		{
			if (Can(slot, PERM_RESPAWN) && DoRespawn(target))
				ShowActivity(slot, "Activity Respawned", name, false);
		}
		case Admin_Team:
		{
			if (Can(slot, PERM_TEAM) && DoTeam(target, value))
				TeamActivity(slot, name, false, value);
		}
	}
}

CenterHtmlMenu BuildSlapMenu(int slot)
{
	CenterHtmlMenu menu = NewMenu(slot, "Menu Slap Damage");
	char text[16];
	for (int i = 0; i < sizeof(g_SlapDamages); i++)
	{
		Source2ModUtils.IntToString(g_SlapDamages[i], text, sizeof(text));
		menu.AddMenuOption(text, Menu_SlapDamage, g_SlapDamages[i]);
	}
	menu.ItemsPerPage = 6;
	return menu;
}

public void Menu_SlapDamage(CCSPlayerController player, CenterHtmlMenu menu, int option, any data)
{
	RunMenuAction(player.GetSlot(), data);
}

CenterHtmlMenu BuildTeamMenu(int slot)
{
	CenterHtmlMenu menu = NewMenu(slot, "Menu Pick Team");
	AddOption(menu, slot, "Team T", Menu_Team, CS_TEAM_T);
	AddOption(menu, slot, "Team CT", Menu_Team, CS_TEAM_CT);
	AddOption(menu, slot, "Team Spectator", Menu_Team, CS_TEAM_SPECTATOR);
	return menu;
}

public void Menu_Team(CCSPlayerController player, CenterHtmlMenu menu, int option, any data)
{
	RunMenuAction(player.GetSlot(), data);
}

CenterHtmlMenu BuildMapsMenu(int slot)
{
	CenterHtmlMenu menu = NewMenu(slot, "Menu Pick Map");
	Source2ModMaps.ReadMapList(g_Settings.mapList, MAPLIST_FLAG_MAPSFOLDER | MAPLIST_FLAG_CLEARARRAY, g_MenuMaps);
	char map[PLATFORM_MAX_PATH];
	for (int i = 0; i < g_MenuMaps.Length; i++)
	{
		g_MenuMaps.GetString(i, map, sizeof(map));
		menu.AddMenuOption(map, Menu_Map, i);
	}
	if (menu.OptionCount() == 0)
		AddOption(menu, slot, "Menu No Maps", Menu_Map, -1, true);
	return menu;
}

public void Menu_Map(CCSPlayerController player, CenterHtmlMenu menu, int option, any data)
{
	int slot = player.GetSlot();
	if (data < 0 || data >= g_MenuMaps.Length || !Can(slot, PERM_MAP))
		return;
	char map[PLATFORM_MAX_PATH];
	g_MenuMaps.GetString(data, map, sizeof(map));
	ChangeMap(slot, map);
}
