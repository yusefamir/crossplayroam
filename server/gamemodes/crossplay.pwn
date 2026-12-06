/*
    ============================================================
     CROSSPLAY ROAM  -  open.mp starter gamemode (PC + Mobile)
    ============================================================
     - Works with SA-MP 0.3.7 clients (PC) and Android launchers
       that speak 0.3.7 (R1 / R5).
     - No plugins needed. Accounts use the built-in SQLite
       (scriptfiles/crossplay.db) and SHA256 + salt.
     - Everything is reachable from /menu, so mobile players do
       not have to type commands.
     - No custom models, no CLEO/ASI features, and no textdraws
       on purpose, so every client sees the same thing.

     Edit the EDIT THESE block below first.
*/

#include <open.mp>

// ===================== EDIT THESE =====================
// The first account registered with this exact nickname becomes
// admin level 3. Change it to YOUR nickname, then register it
// before anyone else does.
#define OWNER_NAME        "Joseph_Kingsman"
#define SERVER_NAME       "Crossplay Roam"
#define SERVER_MODE_TEXT  "Freeroam / Jobs"
#define START_MONEY       5000
#define PAYDAY_MINUTES    5
#define PAYDAY_AMOUNT     500
// ======================================================

#define DB_FILE           "crossplay.db"
#define MIN_PASSWORD_LEN  6
#define MAX_PASSWORD_LEN  32
#define MAX_LOGIN_TRIES   3
#define CHAT_COOLDOWN_MS  800
#define CMD_COOLDOWN_MS   300
#define HEAL_COST         250
#define COURIER_STOPS     5

// Colours are 0xRRGGBBAA
#define COL_WHITE   0xFFFFFFFF
#define COL_INFO    0x4FC3F7FF
#define COL_GOOD    0x66BB6AFF
#define COL_BAD     0xEF5350FF
#define COL_WARN    0xFFCA28FF
#define COL_ADMIN   0xFF7043FF
#define COL_PM      0xCE93D8FF
#define COL_ME      0xC2A2DAFF

#define IS(%0)      (!strcmp(cmd, %0, true))

enum
{
    DLG_REGISTER = 1000,
    DLG_LOGIN,
    DLG_MENU,
    DLG_VEHICLES,
    DLG_TELEPORT,
    DLG_WEAPONS,
    DLG_JOB,
    DLG_INFO
}

enum E_PLAYER
{
    bool:pLogged,
    bool:pHasAccount,
    pTries,
    pAdmin,
    pMoney,
    pScore,
    pKills,
    pDeaths,
    pPlaytime,
    pSkin,
    pVehicle,
    pJobStage,       // 0 = off, 1 = going to pickup, 2 = delivering
    pJobPickup,
    pJobDrop,
    pJobDeliveries,
    pLastChat,
    pLastCmd,
    pSalt[17],
    pHash[65]
}

new gP[MAX_PLAYERS][E_PLAYER];
new DB:gDB;
new gMinuteCount;
new gTipIndex;

// ---------------------------------------------------------
//  Data tables (easy to edit from a phone)
// ---------------------------------------------------------
enum E_VEH { vehName[20], vehModel }
new const gVehicles[][E_VEH] =
{
    {"Infernus", 411},   {"Turismo", 451},     {"Bullet", 541},
    {"Sultan", 560},     {"Elegy", 562},       {"Banshee", 429},
    {"Buffalo", 402},    {"Rancher", 489},     {"Monster Truck", 556},
    {"Hotknife", 434},   {"NRG-500 (bike)", 522}, {"PCJ-600 (bike)", 461},
    {"Sanchez (dirt)", 468}, {"BMX", 481},     {"Taxi", 420},
    {"Maverick (heli)", 487}, {"Dodo (plane)", 593}, {"Jetmax (boat)", 493}
};

// The first COURIER_STOPS entries are also the courier job stops
enum E_LOC { locName[24], Float:locX, Float:locY, Float:locZ, Float:locA }
new const gLocs[][E_LOC] =
{
    {"LS City Hall",        1481.0,  -1750.0, 15.4,  0.0},
    {"Grove Street",        2495.3,  -1688.7, 13.5,  0.0},
    {"Santa Maria Pier",     369.0,  -2037.0,  7.7, 90.0},
    {"LS Airport",          1642.3,  -2333.3, 13.5,  0.0},
    {"Idlewood Pizza",      2105.5,  -1806.6, 13.5, 90.0},
    {"SF Cranberry Station", -1975.0,   117.0, 27.7,  0.0},
    {"LV Four Dragons",     2027.0,   1008.2, 10.8,  0.0}
};

enum E_WEAPON { wepName[16], WEAPON:wepId, wepAmmo, wepPrice }
new const gShop[][E_WEAPON] =
{
    {"Deagle",    WEAPON_DEAGLE,    70,  2000},
    {"Shotgun",   WEAPON_SHOTGUN,   40,  1500},
    {"MP5",       WEAPON_MP5,      150,  2500},
    {"AK-47",     WEAPON_AK47,     150,  4000},
    {"Sniper",    WEAPON_SNIPER,    20,  5000},
    {"Parachute", WEAPON_PARACHUTE,  1,   500}
};

new const gTips[][] =
{
    "Tip: type /menu for a touch-friendly menu. No typing needed.",
    "Tip: /car spawns a vehicle, /tp teleports, /job starts the courier job.",
    "Tip: /pay <id or name> <amount> sends money to a friend.",
    "Tip: you get a payday every few minutes while you are online.",
    "Tip: /report <message> contacts the admins."
};

new const gSaltChars[] = "abcdefghijklmnopqrstuvwxyz0123456789";

// ---------------------------------------------------------
//  Small helpers
// ---------------------------------------------------------
stock Info(playerid, const text[]) { SendClientMessage(playerid, COL_INFO, "%s", text); }
stock Good(playerid, const text[]) { SendClientMessage(playerid, COL_GOOD, "%s", text); }
stock Bad(playerid, const text[])  { SendClientMessage(playerid, COL_BAD,  "%s", text); }

stock SplitWord(const src[], word[], wordLen, rest[], restLen)
{
    new i = 0, w = 0, r = 0, len = strlen(src);
    while (i < len && src[i] == ' ') i++;
    while (i < len && src[i] != ' ' && w < wordLen - 1) word[w++] = src[i++];
    word[w] = 0;
    while (i < len && src[i] == ' ') i++;
    while (i < len && r < restLen - 1) rest[r++] = src[i++];
    rest[r] = 0;
}

stock FindTarget(const input[])
{
    if (!input[0]) return INVALID_PLAYER_ID;

    if (input[0] >= '0' && input[0] <= '9')
    {
        new id = strval(input);
        if (id >= 0 && id < MAX_PLAYERS && IsPlayerConnected(id) && gP[id][pLogged]) return id;
        return INVALID_PLAYER_ID;
    }

    new found = INVALID_PLAYER_ID, matches = 0, name[MAX_PLAYER_NAME + 1];
    for (new i = 0, n = GetMaxPlayers(); i < n; i++)
    {
        if (!IsPlayerConnected(i) || !gP[i][pLogged]) continue;
        GetPlayerName(i, name, sizeof name);
        if (strfind(name, input, true) != -1)
        {
            found = i;
            matches++;
        }
    }
    if (matches == 1) return found;
    return INVALID_PLAYER_ID;
}

stock bool:NeedAdmin(playerid, level)
{
    if (gP[playerid][pAdmin] >= level || IsPlayerAdmin(playerid)) return true;
    Bad(playerid, "You are not allowed to use this command.");
    return false;
}

stock SendAdmins(colour, const text[])
{
    for (new i = 0, n = GetMaxPlayers(); i < n; i++)
    {
        if (IsPlayerConnected(i) && gP[i][pLogged] && gP[i][pAdmin] > 0)
        {
            SendClientMessage(i, colour, "%s", text);
        }
    }
}

stock ResetPlayerData(playerid)
{
    gP[playerid][pLogged] = false;
    gP[playerid][pHasAccount] = false;
    gP[playerid][pTries] = 0;
    gP[playerid][pAdmin] = 0;
    gP[playerid][pMoney] = START_MONEY;
    gP[playerid][pScore] = 0;
    gP[playerid][pKills] = 0;
    gP[playerid][pDeaths] = 0;
    gP[playerid][pPlaytime] = 0;
    gP[playerid][pSkin] = 0;
    gP[playerid][pVehicle] = 0;
    gP[playerid][pJobStage] = 0;
    gP[playerid][pJobPickup] = 0;
    gP[playerid][pJobDrop] = 0;
    gP[playerid][pJobDeliveries] = 0;
    gP[playerid][pLastChat] = 0;
    gP[playerid][pLastCmd] = 0;
    gP[playerid][pSalt][0] = 0;
    gP[playerid][pHash][0] = 0;
}

forward DelayedKick(playerid);
public DelayedKick(playerid)
{
    Kick(playerid);
    return 1;
}

stock KickLater(playerid)
{
    SetTimerEx("DelayedKick", 700, false, "i", playerid);
}

// ---------------------------------------------------------
//  Database: accounts
// ---------------------------------------------------------
stock bool:NameIsSafe(const name[])
{
    // SA-MP names cannot contain quotes anyway; this is a belt-and-braces check
    return (strfind(name, "'") == -1 && strfind(name, "\"") == -1 && strfind(name, ";") == -1);
}

stock LoadAccount(playerid)
{
    new name[MAX_PLAYER_NAME + 1], query[256];
    GetPlayerName(playerid, name, sizeof name);

    format(query, sizeof query,
        "SELECT hash, salt, money, score, admin, kills, deaths, playtime, skin FROM players WHERE name = '%s' LIMIT 1",
        name);

    new DBResult:res = DB_ExecuteQuery(gDB, query);
    if (res && DB_GetRowCount(res) > 0)
    {
        DB_GetFieldStringByName(res, "hash", gP[playerid][pHash], 65);
        DB_GetFieldStringByName(res, "salt", gP[playerid][pSalt], 17);
        gP[playerid][pMoney]    = DB_GetFieldIntByName(res, "money");
        gP[playerid][pScore]    = DB_GetFieldIntByName(res, "score");
        gP[playerid][pAdmin]    = DB_GetFieldIntByName(res, "admin");
        gP[playerid][pKills]    = DB_GetFieldIntByName(res, "kills");
        gP[playerid][pDeaths]   = DB_GetFieldIntByName(res, "deaths");
        gP[playerid][pPlaytime] = DB_GetFieldIntByName(res, "playtime");
        gP[playerid][pSkin]     = DB_GetFieldIntByName(res, "skin");
        gP[playerid][pHasAccount] = true;
    }
    if (res) DB_FreeResultSet(res);
}

stock SaveAccount(playerid)
{
    if (!gP[playerid][pLogged]) return;

    new name[MAX_PLAYER_NAME + 1], ip[16], query[384];
    GetPlayerName(playerid, name, sizeof name);
    GetPlayerIp(playerid, ip, sizeof ip);

    format(query, sizeof query,
        "UPDATE players SET money=%d, score=%d, admin=%d, kills=%d, deaths=%d, playtime=%d, skin=%d, last_ip='%s' WHERE name='%s'",
        GetPlayerMoney(playerid), GetPlayerScore(playerid), gP[playerid][pAdmin],
        gP[playerid][pKills], gP[playerid][pDeaths], gP[playerid][pPlaytime],
        gP[playerid][pSkin], ip, name);

    new DBResult:res = DB_ExecuteQuery(gDB, query);
    if (res) DB_FreeResultSet(res);
}

stock DoRegister(playerid, const password[])
{
    new name[MAX_PLAYER_NAME + 1], ip[16], salt[17], hash[65], query[448];
    GetPlayerName(playerid, name, sizeof name);
    GetPlayerIp(playerid, ip, sizeof ip);

    for (new i = 0; i < 16; i++) salt[i] = gSaltChars[random(sizeof gSaltChars - 1)];
    salt[16] = 0;
    SHA256_PassHash(password, salt, hash, sizeof hash);

    new admin = 0;
    if (!strcmp(name, OWNER_NAME, true)) admin = 3;

    format(query, sizeof query,
        "INSERT INTO players (name, hash, salt, money, score, admin, kills, deaths, playtime, skin, last_ip) VALUES ('%s','%s','%s',%d,0,%d,0,0,0,0,'%s')",
        name, hash, salt, START_MONEY, admin, ip);

    new DBResult:res = DB_ExecuteQuery(gDB, query);
    if (res) DB_FreeResultSet(res);

    gP[playerid][pHasAccount] = true;
    gP[playerid][pAdmin] = admin;
    gP[playerid][pMoney] = START_MONEY;
}

// ---------------------------------------------------------
//  Login / spawn
// ---------------------------------------------------------
stock ShowAuthDialog(playerid, const error[] = "")
{
    new name[MAX_PLAYER_NAME + 1], body[400];
    GetPlayerName(playerid, name, sizeof name);

    if (gP[playerid][pHasAccount])
    {
        format(body, sizeof body,
            "{FFFFFF}Welcome back, {4FC3F7}%s{FFFFFF}!\nEnter your password to log in:\n\n{EF5350}%s",
            name, error);
        ShowPlayerDialog(playerid, DLG_LOGIN, DIALOG_STYLE_PASSWORD, "Login", body, "Login", "Quit");
    }
    else
    {
        format(body, sizeof body,
            "{FFFFFF}Welcome, {4FC3F7}%s{FFFFFF}!\nThis nickname is not registered yet.\nChoose a password (%d-%d characters):\n\n{EF5350}%s",
            name, MIN_PASSWORD_LEN, MAX_PASSWORD_LEN, error);
        ShowPlayerDialog(playerid, DLG_REGISTER, DIALOG_STYLE_PASSWORD, "Register", body, "Register", "Quit");
    }
}

stock ApplySpawn(playerid)
{
    new i = random(COURIER_STOPS);
    SetSpawnInfo(playerid, NO_TEAM, gP[playerid][pSkin],
        gLocs[i][locX] + float(random(5)) - 2.0, gLocs[i][locY] + float(random(5)) - 2.0,
        gLocs[i][locZ], gLocs[i][locA]);
}

stock FinishLogin(playerid)
{
    gP[playerid][pLogged] = true;
    gP[playerid][pTries] = 0;

    ResetPlayerMoney(playerid);
    GivePlayerMoney(playerid, gP[playerid][pMoney]);
    SetPlayerScore(playerid, gP[playerid][pScore]);

    new name[MAX_PLAYER_NAME + 1], msg[144];
    GetPlayerName(playerid, name, sizeof name);

    Good(playerid, "You are logged in. Type /menu to open the menu, or /help for commands.");
    if (gP[playerid][pAdmin] > 0)
    {
        format(msg, sizeof msg, "You are logged in as admin level %d.", gP[playerid][pAdmin]);
        Info(playerid, msg);
    }

    format(msg, sizeof msg, "%s (ID %d) joined the server.", name, playerid);
    SendClientMessageToAll(COL_WARN, "%s", msg);

    ApplySpawn(playerid);
    SpawnPlayer(playerid);
}

// ---------------------------------------------------------
//  Vehicles
// ---------------------------------------------------------
stock DestroyPlayerVehicle(playerid)
{
    if (gP[playerid][pVehicle] != 0)
    {
        DestroyVehicle(gP[playerid][pVehicle]);
        gP[playerid][pVehicle] = 0;
    }
}

stock SpawnCar(playerid, model)
{
    new Float:x, Float:y, Float:z, Float:a;
    GetPlayerPos(playerid, x, y, z);
    GetPlayerFacingAngle(playerid, a);

    DestroyPlayerVehicle(playerid);

    new vid = CreateVehicle(model, x, y, z + 0.5, a, -1, -1, 120);
    if (vid == INVALID_VEHICLE_ID)
    {
        Bad(playerid, "Could not create the vehicle. Try again.");
        return;
    }

    LinkVehicleToInterior(vid, GetPlayerInterior(playerid));
    SetVehicleVirtualWorld(vid, GetPlayerVirtualWorld(playerid));
    PutPlayerInVehicle(playerid, vid, 0);
    AddVehicleComponent(vid, 1010); // nitro (ignored by vehicles that cannot use it)
    gP[playerid][pVehicle] = vid;

    Good(playerid, "Vehicle spawned. /dv removes it, /fix repairs, /flip rights it.");
}

stock ShowVehicleDialog(playerid)
{
    new list[512];
    for (new i = 0; i < sizeof gVehicles; i++)
    {
        strcat(list, gVehicles[i][vehName]);
        strcat(list, "\n");
    }
    ShowPlayerDialog(playerid, DLG_VEHICLES, DIALOG_STYLE_LIST, "Spawn a vehicle", list, "Spawn", "Back");
}

stock CmdCar(playerid, const params[])
{
    if (!params[0] || params[0] < '0' || params[0] > '9')
    {
        ShowVehicleDialog(playerid);
        return;
    }
    new model = strval(params);
    if (model < 400 || model > 611)
    {
        Bad(playerid, "Vehicle model must be between 400 and 611. Use /car with no number for a list.");
        return;
    }
    SpawnCar(playerid, model);
}

stock CmdFix(playerid)
{
    new vid = GetPlayerVehicleID(playerid);
    if (!vid) { Bad(playerid, "You must be in a vehicle."); return; }
    RepairVehicle(vid);
    Good(playerid, "Vehicle repaired.");
}

stock CmdFlip(playerid)
{
    new vid = GetPlayerVehicleID(playerid);
    if (!vid) { Bad(playerid, "You must be in a vehicle."); return; }
    new Float:x, Float:y, Float:z, Float:a;
    GetVehiclePos(vid, x, y, z);
    GetVehicleZAngle(vid, a);
    SetVehiclePos(vid, x, y, z + 1.5);
    SetVehicleZAngle(vid, a);
    Good(playerid, "Vehicle flipped.");
}

stock CmdNos(playerid)
{
    new vid = GetPlayerVehicleID(playerid);
    if (!vid) { Bad(playerid, "You must be in a vehicle."); return; }
    AddVehicleComponent(vid, 1010);
    Good(playerid, "Nitro installed.");
}

// ---------------------------------------------------------
//  Teleports
// ---------------------------------------------------------
stock ShowTeleportDialog(playerid)
{
    new list[400];
    for (new i = 0; i < sizeof gLocs; i++)
    {
        strcat(list, gLocs[i][locName]);
        strcat(list, "\n");
    }
    ShowPlayerDialog(playerid, DLG_TELEPORT, DIALOG_STYLE_LIST, "Teleport", list, "Go", "Back");
}

stock TeleportTo(playerid, idx)
{
    new vid = GetPlayerVehicleID(playerid);
    SetPlayerInterior(playerid, 0);
    SetPlayerVirtualWorld(playerid, 0);

    if (vid && GetPlayerState(playerid) == PLAYER_STATE_DRIVER)
    {
        LinkVehicleToInterior(vid, 0);
        SetVehicleVirtualWorld(vid, 0);
        SetVehiclePos(vid, gLocs[idx][locX], gLocs[idx][locY], gLocs[idx][locZ] + 1.0);
        SetVehicleZAngle(vid, gLocs[idx][locA]);
    }
    else
    {
        SetPlayerPos(playerid, gLocs[idx][locX], gLocs[idx][locY], gLocs[idx][locZ] + 1.0);
        SetPlayerFacingAngle(playerid, gLocs[idx][locA]);
    }
    SetCameraBehindPlayer(playerid);

    new msg[96];
    format(msg, sizeof msg, "Teleported to %s.", gLocs[idx][locName]);
    Good(playerid, msg);
}

// ---------------------------------------------------------
//  Weapon shop
// ---------------------------------------------------------
stock ShowWeaponDialog(playerid)
{
    new list[256], line[48];
    for (new i = 0; i < sizeof gShop; i++)
    {
        format(line, sizeof line, "%s  -  $%d\n", gShop[i][wepName], gShop[i][wepPrice]);
        strcat(list, line);
    }
    ShowPlayerDialog(playerid, DLG_WEAPONS, DIALOG_STYLE_LIST, "Weapon shop", list, "Buy", "Back");
}

stock BuyWeapon(playerid, idx)
{
    if (GetPlayerMoney(playerid) < gShop[idx][wepPrice])
    {
        Bad(playerid, "You cannot afford that.");
        return;
    }
    GivePlayerMoney(playerid, -gShop[idx][wepPrice]);
    GivePlayerWeapon(playerid, gShop[idx][wepId], gShop[idx][wepAmmo]);

    new msg[96];
    format(msg, sizeof msg, "You bought a %s for $%d.", gShop[idx][wepName], gShop[idx][wepPrice]);
    Good(playerid, msg);
}

// ---------------------------------------------------------
//  Courier job (follow the red marker on the radar / map)
// ---------------------------------------------------------
stock JobShowCheckpoint(playerid)
{
    DisablePlayerCheckpoint(playerid);
    new idx;
    switch (gP[playerid][pJobStage])
    {
        case 1: idx = gP[playerid][pJobPickup];
        case 2: idx = gP[playerid][pJobDrop];
        default: return;
    }
    SetPlayerCheckpoint(playerid, gLocs[idx][locX], gLocs[idx][locY], gLocs[idx][locZ], 4.0);
}

stock JobStart(playerid)
{
    if (gP[playerid][pJobStage] != 0)
    {
        Bad(playerid, "You are already on a job. Use /job to stop it.");
        return;
    }
    new pick = random(COURIER_STOPS), drop;
    do { drop = random(COURIER_STOPS); } while (drop == pick);

    gP[playerid][pJobPickup] = pick;
    gP[playerid][pJobDrop]   = drop;
    gP[playerid][pJobStage]  = 1;
    JobShowCheckpoint(playerid);

    new msg[144];
    format(msg, sizeof msg, "Courier job started. Pick up the package at %s (red marker). A vehicle helps: /car", gLocs[pick][locName]);
    Info(playerid, msg);
}

stock JobStop(playerid)
{
    gP[playerid][pJobStage] = 0;
    DisablePlayerCheckpoint(playerid);
    Info(playerid, "Courier job stopped.");
}

stock ShowJobDialog(playerid)
{
    if (gP[playerid][pJobStage] == 0)
    {
        ShowPlayerDialog(playerid, DLG_JOB, DIALOG_STYLE_MSGBOX, "Courier job",
            "Pick up packages and deliver them around Los Santos.\nThe longer the trip, the more you earn.\n\nStart now?",
            "Start", "Back");
    }
    else
    {
        ShowPlayerDialog(playerid, DLG_JOB, DIALOG_STYLE_MSGBOX, "Courier job",
            "You are on a delivery run.\nFollow the red marker.\n\nStop the job?",
            "Stop job", "Back");
    }
}

public OnPlayerEnterCheckpoint(playerid)
{
    new stage = gP[playerid][pJobStage];
    if (stage == 1)
    {
        gP[playerid][pJobStage] = 2;
        JobShowCheckpoint(playerid);

        new msg[144];
        format(msg, sizeof msg, "Package picked up. Deliver it to %s.", gLocs[gP[playerid][pJobDrop]][locName]);
        Info(playerid, msg);
    }
    else if (stage == 2)
    {
        new a = gP[playerid][pJobPickup], b = gP[playerid][pJobDrop];
        new Float:dx = gLocs[a][locX] - gLocs[b][locX];
        new Float:dy = gLocs[a][locY] - gLocs[b][locY];
        new pay = 200 + floatround(floatsqroot(dx * dx + dy * dy) * 0.4);

        GivePlayerMoney(playerid, pay);
        gP[playerid][pJobDeliveries]++;
        SetPlayerScore(playerid, GetPlayerScore(playerid) + 1);
        GameTextForPlayer(playerid, "~g~Delivered!", 2500, 3);

        new msg[144];
        format(msg, sizeof msg, "Delivery complete: +$%d. Next package is ready. /job to stop.", pay);
        Good(playerid, msg);

        // Chain straight into the next run (less tapping on mobile)
        gP[playerid][pJobPickup] = b;
        new next;
        do { next = random(COURIER_STOPS); } while (next == b);
        gP[playerid][pJobPickup] = next;
        gP[playerid][pJobDrop]   = random(COURIER_STOPS);
        if (gP[playerid][pJobDrop] == next) gP[playerid][pJobDrop] = (next + 1) % COURIER_STOPS;
        gP[playerid][pJobStage]  = 1;
        JobShowCheckpoint(playerid);
    }
    return 1;
}

// ---------------------------------------------------------
//  Menus / info dialogs
// ---------------------------------------------------------
stock ShowMainMenu(playerid)
{
    ShowPlayerDialog(playerid, DLG_MENU, DIALOG_STYLE_LIST, SERVER_NAME,
        "Spawn a vehicle\nTeleports\nWeapon shop\nCourier job\nPlayers online\nMy stats\nCommands help",
        "Select", "Close");
}

stock ShowStats(playerid)
{
    new name[MAX_PLAYER_NAME + 1], body[400];
    GetPlayerName(playerid, name, sizeof name);
    new mins = gP[playerid][pPlaytime];
    format(body, sizeof body,
        "{4FC3F7}%s\n\n{FFFFFF}Money: {66BB6A}$%d\n{FFFFFF}Score: %d\nKills: %d   Deaths: %d\nDeliveries (this session): %d\nPlaytime: %dh %dm\nAdmin level: %d",
        name, GetPlayerMoney(playerid), GetPlayerScore(playerid),
        gP[playerid][pKills], gP[playerid][pDeaths], gP[playerid][pJobDeliveries],
        mins / 60, mins % 60, gP[playerid][pAdmin]);
    ShowPlayerDialog(playerid, DLG_INFO, DIALOG_STYLE_MSGBOX, "My stats", body, "OK", "");
}

stock ShowPlayers(playerid)
{
    new list[1024], line[80], name[MAX_PLAYER_NAME + 1];
    for (new i = 0, n = GetMaxPlayers(); i < n; i++)
    {
        if (!IsPlayerConnected(i) || !gP[i][pLogged]) continue;
        GetPlayerName(i, name, sizeof name);
        format(line, sizeof line, "%s  (ID %d)  score %d  ping %d\n", name, i, GetPlayerScore(i), GetPlayerPing(i));
        if (strlen(list) + strlen(line) < sizeof list - 1) strcat(list, line);
    }
    ShowPlayerDialog(playerid, DLG_INFO, DIALOG_STYLE_MSGBOX, "Players online", list, "OK", "");
}

stock ShowHelp(playerid)
{
    ShowPlayerDialog(playerid, DLG_INFO, DIALOG_STYLE_MSGBOX, "Commands",
        "{4FC3F7}/menu (/m){FFFFFF}  touch-friendly menu\n\
{4FC3F7}/car [model]{FFFFFF}  spawn a vehicle   {4FC3F7}/dv{FFFFFF}  remove it\n\
{4FC3F7}/fix /flip /nos{FFFFFF}  vehicle tools\n\
{4FC3F7}/tp{FFFFFF}  teleports   {4FC3F7}/job{FFFFFF}  courier job\n\
{4FC3F7}/stats /players{FFFFFF}  info\n\
{4FC3F7}/pay <id|name> <amount>{FFFFFF}  send money\n\
{4FC3F7}/pm <id|name> <text>{FFFFFF}  private message\n\
{4FC3F7}/me <action>{FFFFFF}  nearby action text\n\
{4FC3F7}/heal{FFFFFF}  restore health ($250)\n\
{4FC3F7}/skin <0-311>{FFFFFF}  change skin\n\
{4FC3F7}/kill{FFFFFF}  respawn   {4FC3F7}/report <text>{FFFFFF}  call an admin",
        "OK", "");
}

// ---------------------------------------------------------
//  Player commands
// ---------------------------------------------------------
stock CmdPay(playerid, const params[])
{
    new who[24], amt[16];
    SplitWord(params, who, sizeof who, amt, sizeof amt);
    new target = FindTarget(who);
    if (target == INVALID_PLAYER_ID || amt[0] < '0' || amt[0] > '9')
    {
        Bad(playerid, "Usage: /pay <id or name> <amount>");
        return;
    }
    if (target == playerid) { Bad(playerid, "You cannot pay yourself."); return; }

    new amount = strval(amt);
    if (amount <= 0 || amount > GetPlayerMoney(playerid))
    {
        Bad(playerid, "Invalid amount or not enough money.");
        return;
    }

    GivePlayerMoney(playerid, -amount);
    GivePlayerMoney(target, amount);

    new from[MAX_PLAYER_NAME + 1], to[MAX_PLAYER_NAME + 1], msg[144];
    GetPlayerName(playerid, from, sizeof from);
    GetPlayerName(target, to, sizeof to);

    format(msg, sizeof msg, "You sent $%d to %s.", amount, to);
    Good(playerid, msg);
    format(msg, sizeof msg, "%s sent you $%d.", from, amount);
    Good(target, msg);
}

stock CmdPm(playerid, const params[])
{
    new who[24], text[128];
    SplitWord(params, who, sizeof who, text, sizeof text);
    new target = FindTarget(who);
    if (target == INVALID_PLAYER_ID || !text[0])
    {
        Bad(playerid, "Usage: /pm <id or name> <message>");
        return;
    }

    new from[MAX_PLAYER_NAME + 1], to[MAX_PLAYER_NAME + 1], msg[200];
    GetPlayerName(playerid, from, sizeof from);
    GetPlayerName(target, to, sizeof to);

    format(msg, sizeof msg, "PM to %s: %s", to, text);
    SendClientMessage(playerid, COL_PM, "%s", msg);
    format(msg, sizeof msg, "PM from %s (%d): %s", from, playerid, text);
    SendClientMessage(target, COL_PM, "%s", msg);
}

stock CmdMe(playerid, const params[])
{
    if (!params[0]) { Bad(playerid, "Usage: /me <action>"); return; }

    new name[MAX_PLAYER_NAME + 1], msg[200];
    GetPlayerName(playerid, name, sizeof name);
    format(msg, sizeof msg, "* %s %s", name, params);

    new Float:x, Float:y, Float:z;
    GetPlayerPos(playerid, x, y, z);
    for (new i = 0, n = GetMaxPlayers(); i < n; i++)
    {
        if (!IsPlayerConnected(i) || !gP[i][pLogged]) continue;
        if (GetPlayerDistanceFromPoint(i, x, y, z) <= 30.0)
        {
            SendClientMessage(i, COL_ME, "%s", msg);
        }
    }
}

stock CmdHeal(playerid)
{
    if (GetPlayerMoney(playerid) < HEAL_COST) { Bad(playerid, "You cannot afford that."); return; }
    GivePlayerMoney(playerid, -HEAL_COST);
    SetPlayerHealth(playerid, 100.0);
    Good(playerid, "Health restored for $250.");
}

stock CmdSkin(playerid, const params[])
{
    if (!params[0] || params[0] < '0' || params[0] > '9') { Bad(playerid, "Usage: /skin <0-311>"); return; }
    new skin = strval(params);
    if (skin < 0 || skin > 311 || skin == 74) { Bad(playerid, "Invalid skin ID (0-311, not 74)."); return; }
    gP[playerid][pSkin] = skin;
    SetPlayerSkin(playerid, skin);
    Good(playerid, "Skin changed and saved.");
}

stock CmdReport(playerid, const params[])
{
    if (!params[0]) { Bad(playerid, "Usage: /report <message>"); return; }
    new name[MAX_PLAYER_NAME + 1], msg[200];
    GetPlayerName(playerid, name, sizeof name);
    format(msg, sizeof msg, "[REPORT] %s (%d): %s", name, playerid, params);
    SendAdmins(COL_ADMIN, msg);
    Good(playerid, "Report sent to online admins.");
}

// ---------------------------------------------------------
//  Admin commands
// ---------------------------------------------------------
stock CmdKickBan(playerid, const params[], bool:ban)
{
    new who[24], reason[64];
    SplitWord(params, who, sizeof who, reason, sizeof reason);
    new target = FindTarget(who);
    if (target == INVALID_PLAYER_ID) { Bad(playerid, "Player not found. Usage: /kick or /ban <id or name> [reason]"); return; }
    if (!reason[0]) format(reason, sizeof reason, "No reason given");

    new admin[MAX_PLAYER_NAME + 1], victim[MAX_PLAYER_NAME + 1], msg[200];
    GetPlayerName(playerid, admin, sizeof admin);
    GetPlayerName(target, victim, sizeof victim);

    format(msg, sizeof msg, "%s was %s by %s. Reason: %s", victim, ban ? "banned" : "kicked", admin, reason);
    SendClientMessageToAll(COL_ADMIN, "%s", msg);

    if (ban) BanEx(target, reason);
    else KickLater(target);
}

stock CmdSetAdmin(playerid, const params[])
{
    new who[24], lv[8];
    SplitWord(params, who, sizeof who, lv, sizeof lv);
    new target = FindTarget(who);
    if (target == INVALID_PLAYER_ID || lv[0] < '0' || lv[0] > '9')
    {
        Bad(playerid, "Usage: /setadmin <id or name> <0-3>");
        return;
    }
    new level = strval(lv);
    if (level < 0 || level > 3) { Bad(playerid, "Level must be 0-3."); return; }

    gP[target][pAdmin] = level;
    SaveAccount(target);

    new msg[100];
    format(msg, sizeof msg, "Your admin level is now %d.", level);
    Info(target, msg);
    Good(playerid, "Admin level updated.");
}

stock CmdGoto(playerid, const params[], bool:bring)
{
    new target = FindTarget(params);
    if (target == INVALID_PLAYER_ID) { Bad(playerid, "Player not found. Usage: /goto or /bring <id or name>"); return; }

    new mover = bring ? target : playerid;
    new anchor = bring ? playerid : target;

    new Float:x, Float:y, Float:z;
    GetPlayerPos(anchor, x, y, z);
    SetPlayerInterior(mover, GetPlayerInterior(anchor));
    SetPlayerVirtualWorld(mover, GetPlayerVirtualWorld(anchor));
    SetPlayerPos(mover, x + 1.5, y, z + 0.5);
    Good(playerid, bring ? "Player brought to you." : "Teleported to the player.");
}

stock CmdGiveMoney(playerid, const params[])
{
    new who[24], amt[16];
    SplitWord(params, who, sizeof who, amt, sizeof amt);
    new target = FindTarget(who);
    if (target == INVALID_PLAYER_ID || !amt[0]) { Bad(playerid, "Usage: /givemoney <id or name> <amount>"); return; }
    GivePlayerMoney(target, strval(amt));
    Good(playerid, "Money given.");
}

stock CmdAnnounce(playerid, const params[])
{
    if (!params[0]) { Bad(playerid, "Usage: /announce <message>"); return; }
    SendClientMessageToAll(COL_WARN, "[ANNOUNCEMENT] %s", params);
    GameTextForAll("~y~Announcement", 3000, 3);
}

stock CmdAdminChat(playerid, const params[])
{
    if (!params[0]) { Bad(playerid, "Usage: /a <message>"); return; }
    new name[MAX_PLAYER_NAME + 1], msg[200];
    GetPlayerName(playerid, name, sizeof name);
    format(msg, sizeof msg, "[ADMIN] %s: %s", name, params);
    SendAdmins(COL_ADMIN, msg);
}

// ---------------------------------------------------------
//  Command dispatcher
// ---------------------------------------------------------
public OnPlayerCommandText(playerid, cmdtext[])
{
    if (!gP[playerid][pLogged])
    {
        Bad(playerid, "Log in first.");
        return 1;
    }

    new tick = GetTickCount();
    if (tick - gP[playerid][pLastCmd] < CMD_COOLDOWN_MS) return 1;
    gP[playerid][pLastCmd] = tick;

    new cmd[24], params[144];
    SplitWord(cmdtext, cmd, sizeof cmd, params, sizeof params);

    // --- everyone ---
    if      (IS("/menu") || IS("/m"))  ShowMainMenu(playerid);
    else if (IS("/help") || IS("/cmds")) ShowHelp(playerid);
    else if (IS("/stats"))             ShowStats(playerid);
    else if (IS("/players"))           ShowPlayers(playerid);
    else if (IS("/car"))               CmdCar(playerid, params);
    else if (IS("/dv"))                { DestroyPlayerVehicle(playerid); Info(playerid, "Your vehicle was removed."); }
    else if (IS("/fix"))               CmdFix(playerid);
    else if (IS("/flip"))              CmdFlip(playerid);
    else if (IS("/nos"))               CmdNos(playerid);
    else if (IS("/tp"))                ShowTeleportDialog(playerid);
    else if (IS("/job"))               ShowJobDialog(playerid);
    else if (IS("/pay"))               CmdPay(playerid, params);
    else if (IS("/pm"))                CmdPm(playerid, params);
    else if (IS("/me"))                CmdMe(playerid, params);
    else if (IS("/heal"))              CmdHeal(playerid);
    else if (IS("/skin"))              CmdSkin(playerid, params);
    else if (IS("/kill"))              SetPlayerHealth(playerid, 0.0);
    else if (IS("/report"))            CmdReport(playerid, params);
    // --- admins ---
    else if (IS("/a"))                 { if (NeedAdmin(playerid, 1)) CmdAdminChat(playerid, params); }
    else if (IS("/announce"))          { if (NeedAdmin(playerid, 1)) CmdAnnounce(playerid, params); }
    else if (IS("/kick"))              { if (NeedAdmin(playerid, 1)) CmdKickBan(playerid, params, false); }
    else if (IS("/goto"))              { if (NeedAdmin(playerid, 1)) CmdGoto(playerid, params, false); }
    else if (IS("/bring"))             { if (NeedAdmin(playerid, 2)) CmdGoto(playerid, params, true); }
    else if (IS("/ban"))               { if (NeedAdmin(playerid, 2)) CmdKickBan(playerid, params, true); }
    else if (IS("/givemoney"))         { if (NeedAdmin(playerid, 3)) CmdGiveMoney(playerid, params); }
    else if (IS("/setadmin"))          { if (NeedAdmin(playerid, 3)) CmdSetAdmin(playerid, params); }
    else Bad(playerid, "Unknown command. Type /menu or /help.");

    return 1;
}

// ---------------------------------------------------------
//  Dialogs
// ---------------------------------------------------------
public OnDialogResponse(playerid, dialogid, response, listitem, inputtext[])
{
    // Only the auth dialogs may be answered by players who are not logged in
    if (!gP[playerid][pLogged] && dialogid != DLG_REGISTER && dialogid != DLG_LOGIN) return 1;

    switch (dialogid)
    {
        case DLG_REGISTER:
        {
            if (gP[playerid][pLogged] || gP[playerid][pHasAccount]) return 1;
            if (!response) { KickLater(playerid); return 1; }

            new len = strlen(inputtext);
            if (len < MIN_PASSWORD_LEN || len > MAX_PASSWORD_LEN)
            {
                ShowAuthDialog(playerid, "Password length must be 6-32 characters.");
                return 1;
            }
            DoRegister(playerid, inputtext);
            FinishLogin(playerid);
            return 1;
        }
        case DLG_LOGIN:
        {
            if (gP[playerid][pLogged] || !gP[playerid][pHasAccount]) return 1;
            if (!response) { KickLater(playerid); return 1; }

            new hash[65];
            SHA256_PassHash(inputtext, gP[playerid][pSalt], hash, sizeof hash);
            if (!strcmp(hash, gP[playerid][pHash]))
            {
                FinishLogin(playerid);
                return 1;
            }

            gP[playerid][pTries]++;
            if (gP[playerid][pTries] >= MAX_LOGIN_TRIES)
            {
                Bad(playerid, "Too many wrong passwords. You were kicked.");
                KickLater(playerid);
                return 1;
            }
            new err[64];
            format(err, sizeof err, "Wrong password (%d/%d).", gP[playerid][pTries], MAX_LOGIN_TRIES);
            ShowAuthDialog(playerid, err);
            return 1;
        }
        case DLG_MENU:
        {
            if (!response) return 1;
            switch (listitem)
            {
                case 0: ShowVehicleDialog(playerid);
                case 1: ShowTeleportDialog(playerid);
                case 2: ShowWeaponDialog(playerid);
                case 3: ShowJobDialog(playerid);
                case 4: ShowPlayers(playerid);
                case 5: ShowStats(playerid);
                case 6: ShowHelp(playerid);
            }
            return 1;
        }
        case DLG_VEHICLES:
        {
            if (!response) { ShowMainMenu(playerid); return 1; }
            if (listitem >= 0 && listitem < sizeof gVehicles) SpawnCar(playerid, gVehicles[listitem][vehModel]);
            return 1;
        }
        case DLG_TELEPORT:
        {
            if (!response) { ShowMainMenu(playerid); return 1; }
            if (listitem >= 0 && listitem < sizeof gLocs) TeleportTo(playerid, listitem);
            return 1;
        }
        case DLG_WEAPONS:
        {
            if (!response) { ShowMainMenu(playerid); return 1; }
            if (listitem >= 0 && listitem < sizeof gShop)
            {
                BuyWeapon(playerid, listitem);
                ShowWeaponDialog(playerid);
            }
            return 1;
        }
        case DLG_JOB:
        {
            if (!response) { ShowMainMenu(playerid); return 1; }
            if (gP[playerid][pJobStage] == 0) JobStart(playerid);
            else JobStop(playerid);
            return 1;
        }
        case DLG_INFO:
        {
            return 1;
        }
    }
    return 0;
}

// ---------------------------------------------------------
//  Core callbacks
// ---------------------------------------------------------
main()
{
    // Required entry point (can stay empty)
}

public OnGameModeInit()
{
    SetGameModeText(SERVER_MODE_TEXT);

    ShowNameTags(true);
    UsePlayerPedAnims();
    DisableInteriorEnterExits();
    EnableStuntBonusForAll(false);

    // At least one class must exist; players are auto-spawned after login
    AddPlayerClass(0, gLocs[0][locX], gLocs[0][locY], gLocs[0][locZ], gLocs[0][locA]);

    gDB = DB_Open(DB_FILE);
    if (gDB == DB:0)
    {
        print("[crossplay] FATAL: could not open the database file.");
    }
    else
    {
        new DBResult:res = DB_ExecuteQuery(gDB,
            "CREATE TABLE IF NOT EXISTS players (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE COLLATE NOCASE, hash TEXT, salt TEXT, money INTEGER DEFAULT 5000, score INTEGER DEFAULT 0, admin INTEGER DEFAULT 0, kills INTEGER DEFAULT 0, deaths INTEGER DEFAULT 0, playtime INTEGER DEFAULT 0, skin INTEGER DEFAULT 0, last_ip TEXT)");
        if (res) DB_FreeResultSet(res);
    }

    SetTimer("MinuteTick", 60000, true);
    SetTimer("AnnounceTip", 180000, true);

    print("[crossplay] Crossplay Roam loaded.");
    return 1;
}

public OnGameModeExit()
{
    for (new i = 0, n = GetMaxPlayers(); i < n; i++)
    {
        if (IsPlayerConnected(i)) SaveAccount(i);
    }
    if (gDB != DB:0) DB_Close(gDB);
    return 1;
}

forward MinuteTick();
public MinuteTick()
{
    gMinuteCount++;
    new bool:payday = (gMinuteCount % PAYDAY_MINUTES == 0);

    for (new i = 0, n = GetMaxPlayers(); i < n; i++)
    {
        if (!IsPlayerConnected(i) || !gP[i][pLogged]) continue;

        gP[i][pPlaytime]++;
        if (payday)
        {
            GivePlayerMoney(i, PAYDAY_AMOUNT);
            SetPlayerScore(i, GetPlayerScore(i) + 1);
            GameTextForPlayer(i, "~g~PAYDAY", 3000, 1);
            new msg[64];
            format(msg, sizeof msg, "Payday: +$%d", PAYDAY_AMOUNT);
            Good(i, msg);
            SaveAccount(i);
        }
    }
    return 1;
}

forward AnnounceTip();
public AnnounceTip()
{
    SendClientMessageToAll(COL_INFO, "%s", gTips[gTipIndex]);
    gTipIndex = (gTipIndex + 1) % sizeof gTips;
    return 1;
}

public OnPlayerConnect(playerid)
{
    ResetPlayerData(playerid);

    new name[MAX_PLAYER_NAME + 1];
    GetPlayerName(playerid, name, sizeof name);
    if (!NameIsSafe(name))
    {
        Bad(playerid, "Your nickname contains forbidden characters.");
        KickLater(playerid);
        return 1;
    }

    SendClientMessage(playerid, COL_INFO, "Welcome to %s! Works on PC and mobile.", SERVER_NAME);
    LoadAccount(playerid);
    ShowAuthDialog(playerid);
    return 1;
}

public OnPlayerDisconnect(playerid, reason)
{
    SaveAccount(playerid);
    DestroyPlayerVehicle(playerid);

    if (gP[playerid][pLogged])
    {
        new name[MAX_PLAYER_NAME + 1], msg[100];
        GetPlayerName(playerid, name, sizeof name);
        format(msg, sizeof msg, "%s left the server.", name);
        SendClientMessageToAll(COL_WARN, "%s", msg);
    }
    ResetPlayerData(playerid);
    return 1;
}

public OnPlayerRequestClass(playerid, classid)
{
    if (gP[playerid][pLogged])
    {
        // Skip the class screen (fiddly on phones) and spawn straight away
        ApplySpawn(playerid);
        SpawnPlayer(playerid);
    }
    else
    {
        SetPlayerCameraPos(playerid, 1460.0, -1700.0, 40.0);
        SetPlayerCameraLookAt(playerid, gLocs[0][locX], gLocs[0][locY], gLocs[0][locZ]);
    }
    return 1;
}

public OnPlayerRequestSpawn(playerid)
{
    if (!gP[playerid][pLogged]) return 0;
    return 1;
}

public OnPlayerSpawn(playerid)
{
    if (!gP[playerid][pLogged]) return 1;

    SetPlayerInterior(playerid, 0);
    SetPlayerHealth(playerid, 100.0);
    SetCameraBehindPlayer(playerid);
    JobShowCheckpoint(playerid);
    return 1;
}

public OnPlayerDeath(playerid, killerid, WEAPON:reason)
{
    gP[playerid][pDeaths]++;
    DestroyPlayerVehicle(playerid);

    if (killerid != INVALID_PLAYER_ID && killerid != playerid && gP[killerid][pLogged])
    {
        gP[killerid][pKills]++;
        GivePlayerMoney(killerid, 200);
        GameTextForPlayer(killerid, "~r~+$200", 2000, 3);
    }
    SendDeathMessage(killerid, playerid, _:reason);
    return 1;
}

public OnPlayerText(playerid, text[])
{
    if (!gP[playerid][pLogged]) return 0;

    new tick = GetTickCount();
    if (tick - gP[playerid][pLastChat] < CHAT_COOLDOWN_MS)
    {
        Bad(playerid, "Slow down: you are chatting too fast.");
        return 0;
    }
    gP[playerid][pLastChat] = tick;
    return 1;
}
