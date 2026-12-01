--[[
	unit.lua
		Unit module for BagSync
		Special Thanks:  This module was inspired by LibItemCache-2.0.lua credit to jaliborc

		BagSync - All Rights Reserved - (c) 2025
		License included with addon.

--]]

local BSYC = select(2, ...) --grab the addon namespace
local Unit = BSYC:NewModule("Unit")

local wipe = _G.wipe
local ipairs = _G.ipairs
local strmatch = _G.strmatch
local strlower = _G.string.lower
local strgsub = _G.string.gsub
local strsub = _G.string.sub
local tconcat = _G.table.concat
local tsort = _G.table.sort

local GetAutoCompleteRealms = _G.GetAutoCompleteRealms
local GetRealmName = _G.GetRealmName
local UnitName = _G.UnitName
local UnitFactionGroup = _G.UnitFactionGroup
local UnitClass = _G.UnitClass
local UnitRace = _G.UnitRace
local UnitGUID = _G.UnitGUID
local UnitSex = _G.UnitSex
local GetGuildInfo = _G.GetGuildInfo
local GetMoney = _G.GetMoney
local GetCursorMoney = _G.GetCursorMoney
local GetPlayerTradeMoney = _G.GetPlayerTradeMoney
local GetNumBattlefieldScores = _G.GetNumBattlefieldScores
local IsActiveBattlefieldArena = _G.IsActiveBattlefieldArena
local InCombatLockdown = _G.InCombatLockdown
local UnitAffectingCombat = _G.UnitAffectingCombat
local C_PetBattles = _G.C_PetBattles

local C_PlayerInteractionManager = _G.C_PlayerInteractionManager
local C_AuctionHouse = _G.C_AuctionHouse
local CanUseVoidStorage = _G.CanUseVoidStorage
local GetVoidItemInfo = _G.GetVoidItemInfo
local CanGuildBankRepair = _G.CanGuildBankRepair
local Enum = _G.Enum

local function Debug(level, ...)
	if BSYC.DEBUG then BSYC.DEBUG(level, "Unit", ...) end
end

local BROKEN_REALMS = {
	['Aggra(Português)'] = 'Aggra (Português)',
	['AzjolNerub'] = 'Azjol-Nerub',
	['Arakarahm'] = 'Arak-arahm',
	['Корольлич'] = 'Король-лич',
}

local GUILD_MARK = "©"
local REALM_SPLIT_PATTERN = '^(.-) *%- *(.+)$'
local REALM_SPACE_PATTERN = '(%l)(%u)'
local REALM_STRIP_PATTERN = '[%p%c%s]'

-- Realm cache tables. Naming convention:
--   COR = Corrected Realm (ApplyBrokenSpacing applied — proper spacing/hyphens restored)
--   RWS = Remove White Space (punctuation, control chars, and whitespace stripped)
--   LC  = Lowercase (strlower of the RWS form)
--
-- Realms_* arrays hold the transformed realm at each stage (indexed, for key generation).
-- RealmChk_* lookup maps store: transformed_form → corrected_form (COR), used by
-- CheckConnectedRealm and GetTrueRealmName to resolve normalized/misspelled realm names.
local Realms
local Realms_RWS = {}
local Realms_LC = {}
local RealmChk_COR = {}
local RealmChk_RWS = {}
local RealmChk_LC = {}

--only normalized realm names (no spaces, ex: AeriePeak) need their spacing put back, otherwise "Realm 5 PvE" becomes "Realm 5 Pv E"
local function ApplyBrokenSpacing(realm)
	if not realm then return realm end
	realm = BROKEN_REALMS[realm] or realm
	if realm:find(" ", 1, true) then return realm end
	return (strgsub(realm, REALM_SPACE_PATTERN, '%1 %2'))
end

--the old spacing fix that was applied to every realm name, used to find data that was saved under a mangled realm
function Unit:GetLegacyRealmName(realm)
	if not realm then return realm end
	realm = BROKEN_REALMS[realm] or realm
	return (strgsub(realm, REALM_SPACE_PATTERN, '%1 %2'))
end

local function StripRealm(realm)
	if not realm then return realm end
	return strgsub(realm, REALM_STRIP_PATTERN, '')
end

local function NormalizeRealmForCompare(realm)
	realm = ApplyBrokenSpacing(realm)
	realm = StripRealm(realm)
	return realm and strlower(realm) or realm
end

-- Helper to normalize a realm name and return all three forms (COR, RWS, LC)
local function NormalizeRealmSingle(realm)
	if not realm then return nil, nil, nil end
	local cor = ApplyBrokenSpacing(realm)
	local rws = StripRealm(cor)
	local lc = strlower(rws)
	return cor, rws, lc
end

--WoW Forever names are unique across the whole region, so a character's surname is part of its name
local RegionalUniqueNamesEnabled = _G.RegionalUniqueNamesEnabled
local NameSeparators = _G.Constants and _G.Constants.CharacterNameSeparatorConsts
local SURNAME_SEPARATOR = (NameSeparators and NameSeparators.CHARACTERNAME_SURNAME_SEPARATOR) or " "

function Unit:IsRegionalNames()
	if RegionalUniqueNamesEnabled then
		local ok, enabled = pcall(RegionalUniqueNamesEnabled)
		if ok and enabled ~= nil then return enabled and true or false end
	end
	return BSYC.IsForever and true or false
end

--Forever characters have a first name and a surname, only the full name is unique.
--UnitName can hand back the full name in one piece, or the surname as the second value, so handle both.
--GetUnitName isn't used here since on Forever its second argument decides whether the surname is shown at all.
local function GetPlayerName()
	local name, surname = UnitName("player")
	if not name or not Unit:IsRegionalNames() then
		return name
	end

	if type(surname) == "string" and surname ~= "" and not name:find(SURNAME_SEPARATOR..surname, 1, true) then
		return name .. SURNAME_SEPARATOR .. surname
	end
	return name
end

--WoW Forever replaced realms with rulesets.  Every character on the same ruleset shares one world, but they can be
--spread over different servers underneath.  So on Forever characters are saved under their ruleset (Forever PvE, Forever PvP, etc..)
local FOREVER_REALM_PREFIX = "Forever "
local playerRealm

local function IsGameRuleActive(rule)
	local gameRules = _G.C_GameRules
	if not rule or not gameRules or not gameRules.IsGameRuleActive then return false end
	local ok, isActive = pcall(gameRules.IsGameRuleActive, rule)
	return ok and isActive and true or false
end

function Unit:GetForeverRuleset()
	if not self:IsRegionalNames() then return end
	local rules = Enum and Enum.GameRule
	if not rules or not _G.C_GameRules then return end
	--a client without the ruleset game rules keeps using the server name
	if not rules.PvPRuleset and not rules.RPRuleset and not rules.HardcoreRuleset then return end

	if IsGameRuleActive(rules.HardcoreRuleset) then return "Hardcore" end

	local isPvP, isRP = IsGameRuleActive(rules.PvPRuleset), IsGameRuleActive(rules.RPRuleset)
	if isPvP and isRP then return "RP-PvP" end
	if isPvP then return "PvP" end
	if isRP then return "RP" end
	return "PvE"
end

--the realm the player is saved under, the server name everywhere except on Forever
function Unit:GetPlayerRealm()
	if playerRealm then return playerRealm end

	local ruleset = self:GetForeverRuleset()
	if ruleset then
		playerRealm = FOREVER_REALM_PREFIX .. ruleset
		Debug(BSYC_DL.INFO, "GetPlayerRealm", playerRealm, GetRealmName())
		return playerRealm
	end
	return GetRealmName()
end

function Unit:IsForeverRealm(realm)
	return type(realm) == "string" and strsub(realm, 1, #FOREVER_REALM_PREFIX) == FOREVER_REALM_PREFIX
end

--every Forever realm starts with "Forever", so the short name is the ruleset instead of the first few letters
--(Forever PvE, Forever PvP, Forever RP, Forever RP-PvP, Forever Hardcore)
function Unit:GetShortRealmName(realm)
	if not realm then return "" end
	if self:IsForeverRealm(realm) then
		return strsub(realm, #FOREVER_REALM_PREFIX + 1)
	end
	return strsub(realm, 1, 5)
end

--older versions saved Forever characters under their server, which ends with the ruleset in English in every region
--(CAMWOW EU5 Realm 5 PvE, CAMWOW US1 Realm 2 PVP, CAMWOW US1 Realm 9 RPPVP, CAMWOW US2 Realm 9 RP PvP, CAMWOW AU1 Realm 3 RP).
--Since the 1.60.1 hotfix GetRealmName() is empty on Forever, so there will never be Hardcore servers saved by name.
local FOREVER_SERVER_RULESETS = {
	{ "rp[%s%-]?pvp$", "RP-PvP" },
	{ "pvp$", "PvP" },
	{ "[%s%-]rp$", "RP" },
	{ "pve$", "PvE" },
}

function Unit:GetForeverRealmFromServer(server)
	if type(server) ~= "string" or self:IsForeverRealm(server) then return end
	local lower = strlower(server)
	--every Forever server starts with CAMWOW, so a normal realm is never touched even if its name ends the same way
	if strsub(lower, 1, 6) ~= "camwow" then return end
	for i = 1, #FOREVER_SERVER_RULESETS do
		local check = FOREVER_SERVER_RULESETS[i]
		if lower:find(check[1]) then
			return FOREVER_REALM_PREFIX .. check[2]
		end
	end
end

local function GetPlayerMoney()
	local money = GetMoney and GetMoney() or 0
	local cursorMoney = GetCursorMoney and GetCursorMoney() or 0
	local tradeMoney = GetPlayerTradeMoney and GetPlayerTradeMoney() or 0
	return money - cursorMoney - tradeMoney
end

--send the close message before the flag drops so we can do one last scan, the server can fire the close events more than once
local function SetLocationState(flagKey, message, isOpen)
	if isOpen then
		Unit[flagKey] = true
		Unit:SendMessage(message, true)
	elseif Unit[flagKey] then
		Unit:SendMessage(message, false)
		Unit[flagKey] = false
	end
end

if C_PlayerInteractionManager and Enum and Enum.PlayerInteractionType then
	local InteractType = Enum.PlayerInteractionType

	-- Lookup table mapping interaction types to their state flags and messages
	local INTERACT_TYPE_MAP = {
		[InteractType.MailInfo] = { flag = "atMailbox", msg = "BAGSYNC_EVENT_MAILBOX" },
		[InteractType.Auctioneer] = { flag = "atAuction", msg = "BAGSYNC_EVENT_AUCTION" },
		[InteractType.VoidStorageBanker] = { flag = "atVoidBank", msg = "BAGSYNC_EVENT_VOIDBANK" },
		[InteractType.GuildBanker] = { flag = "atGuildBank", msg = "BAGSYNC_EVENT_GUILDBANK" },
	}
	if BSYC.hasWarbandAPI then
		INTERACT_TYPE_MAP[InteractType.AccountBanker] = { flag = "atWarbandBank", msg = "BAGSYNC_EVENT_WARBANDBANK" }
	end

	local function HandleInteraction(eventName, winArg, isShow)
		local interactInfo = INTERACT_TYPE_MAP[winArg]
		if interactInfo then
			Debug(BSYC_DL.DEBUG, eventName, winArg)
			SetLocationState(interactInfo.flag, interactInfo.msg, isShow)
		end
	end

	function Unit:PLAYER_INTERACTION_MANAGER_FRAME_SHOW(_, winArg)
		HandleInteraction("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", winArg, true)
	end

	function Unit:PLAYER_INTERACTION_MANAGER_FRAME_HIDE(_, winArg)
		HandleInteraction("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", winArg, false)
	end

	Unit:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
	Unit:RegisterEvent("PLAYER_INTERACTION_MANAGER_FRAME_HIDE")
else
	-- Legacy event mapping avoids per-event closures and keeps state logic centralized.
	local LEGACY_EVENT_MAP = {
		MAIL_SHOW = { flag = "atMailbox", msg = "BAGSYNC_EVENT_MAILBOX", open = true },
		MAIL_CLOSED = { flag = "atMailbox", msg = "BAGSYNC_EVENT_MAILBOX", open = false },
		AUCTION_HOUSE_SHOW = { flag = "atAuction", msg = "BAGSYNC_EVENT_AUCTION", open = true },
		AUCTION_HOUSE_CLOSED = { flag = "atAuction", msg = "BAGSYNC_EVENT_AUCTION", open = false },
	}

	function Unit:LEGACY_INTERACTION_EVENT(event)
		local info = LEGACY_EVENT_MAP[event]
		if not info then return end
		SetLocationState(info.flag, info.msg, info.open)
	end

	Unit:RegisterEvent("MAIL_SHOW", "LEGACY_INTERACTION_EVENT")
	Unit:RegisterEvent("MAIL_CLOSED", "LEGACY_INTERACTION_EVENT")
	Unit:RegisterEvent("AUCTION_HOUSE_SHOW", "LEGACY_INTERACTION_EVENT")
	Unit:RegisterEvent("AUCTION_HOUSE_CLOSED", "LEGACY_INTERACTION_EVENT")

	if CanUseVoidStorage and GetVoidItemInfo then
		function Unit:VOID_STORAGE_OPEN()
			SetLocationState("atVoidBank", "BAGSYNC_EVENT_VOIDBANK", true)
		end

		function Unit:VOID_STORAGE_CLOSE()
			SetLocationState("atVoidBank", "BAGSYNC_EVENT_VOIDBANK", false)
		end

		Unit:RegisterEvent("VOID_STORAGE_OPEN")
		Unit:RegisterEvent("VOID_STORAGE_CLOSE")
	end

	if CanGuildBankRepair then
		function Unit:GUILDBANKFRAME_OPENED()
			SetLocationState("atGuildBank", "BAGSYNC_EVENT_GUILDBANK", true)
		end

		function Unit:GUILDBANKFRAME_CLOSED()
			SetLocationState("atGuildBank", "BAGSYNC_EVENT_GUILDBANK", false)
		end

		Unit:RegisterEvent("GUILDBANKFRAME_OPENED")
		Unit:RegisterEvent("GUILDBANKFRAME_CLOSED")
	end
end

--the bank window opens for more than one kind of banker (Banker, CharacterBanker and AccountBanker), so go by the
--bank window events instead of the interaction type.  These fire on every client.
function Unit:BANKFRAME_OPENED()
	SetLocationState("atBank", "BAGSYNC_EVENT_BANK", true)
end

function Unit:BANKFRAME_CLOSED()
	SetLocationState("atBank", "BAGSYNC_EVENT_BANK", false)
end

Unit:RegisterEvent("BANKFRAME_OPENED")
Unit:RegisterEvent("BANKFRAME_CLOSED")

-- Auction house data processing handlers
if not BSYC.IsLegacyAH then
	--the auction house only loads your own auctions when you click the Auctions tab, so ask for them ourselves once the
	--auction house is ready for another request, then save the full list when it comes back
	function Unit:RequestOwnedAuctions()
		self.queryOwnedAuctions = true
	end

	function Unit:AUCTION_HOUSE_THROTTLED_SYSTEM_READY()
		if not self.queryOwnedAuctions or not self.atAuction then return end
		self.queryOwnedAuctions = false
		if C_AuctionHouse.QueryOwnedAuctions then
			C_AuctionHouse.QueryOwnedAuctions({})
		end
	end

	function Unit:OWNED_AUCTIONS_UPDATED()
		self:SendMessage('BAGSYNC_EVENT_AUCTION', self.atAuction, true)
	end

	function Unit:AUCTION_HOUSE_AUCTION_CREATED()
		self:RequestOwnedAuctions()
	end

	function Unit:AUCTION_CANCELED()
		self:RequestOwnedAuctions()
	end

	Unit:RegisterEvent('AUCTION_HOUSE_THROTTLED_SYSTEM_READY')
	Unit:RegisterEvent('OWNED_AUCTIONS_UPDATED')
	Unit:RegisterEvent('AUCTION_HOUSE_AUCTION_CREATED')
	Unit:RegisterEvent('AUCTION_CANCELED')
else
	function Unit:AUCTION_OWNED_LIST_UPDATE()
		self:SendMessage('BAGSYNC_EVENT_AUCTION', self.atAuction, true)
	end

	Unit:RegisterEvent('AUCTION_OWNED_LIST_UPDATE')
end

function Unit:OnEnable()
	if not Unit.realmKey then Unit:DoRealmCollection("OnEnable") end
end

function Unit:DoRealmCollection(source)
	Debug(BSYC_DL.TRACE, "DoRealmCollection", source)

	local realmName = self:GetPlayerRealm()
	--Forever rulesets don't have connected realms, the servers GetAutoCompleteRealms lists are all part of the ruleset
	if self:IsForeverRealm(realmName) then
		Realms = nil
	else
		Realms = GetAutoCompleteRealms and GetAutoCompleteRealms() or nil
	end
	if not Realms or #Realms == 0 then
		Realms = { realmName }
	end

	wipe(Realms_RWS)
	wipe(Realms_LC)
	wipe(RealmChk_COR)
	wipe(RealmChk_RWS)
	wipe(RealmChk_LC)

	--GetRealmName() is always spelled properly, so use it for our own realm instead of rebuilding it from a normalized name
	local playerRWS = StripRealm(realmName)
	local hasPlayerRealm = false
	for i = 1, #Realms do
		if StripRealm(ApplyBrokenSpacing(Realms[i])) == playerRWS then
			hasPlayerRealm = true
			break
		end
	end
	if not hasPlayerRealm then
		Realms[#Realms + 1] = realmName
	end

	for i, realm in ipairs(Realms) do
		local cor = ApplyBrokenSpacing(realm)
		local rws = StripRealm(cor)
		if rws == playerRWS then
			cor = realmName
		end
		local lc = strlower(rws)

		Realms[i] = cor
		RealmChk_COR[cor] = true

		Realms_RWS[i] = rws
		RealmChk_RWS[rws] = cor

		Realms_LC[i] = lc
		RealmChk_LC[lc] = cor
	end

	--this is used to identify cross servers as a unique key.
	--for example guilds that are on cross servers with players from different servers in same guild
	tsort(Realms)
	Unit.realmKey = (#Realms > 0 and tconcat(Realms, ";")) or "?"

	tsort(Realms_RWS)
	Unit.rwsKey = (#Realms_RWS > 0 and tconcat(Realms_RWS, ";")) or "?"

	tsort(Realms_LC)
	Unit.lowerKey = (#Realms_LC > 0 and tconcat(Realms_LC, ";")) or "?"

	Debug(BSYC_DL.TRACE, "DoRealmCollection-realmKey", Unit.realmKey)
	Debug(BSYC_DL.TRACE, "DoRealmCollection-rwsKey", Unit.rwsKey)
	Debug(BSYC_DL.TRACE, "DoRealmCollection-lowerKey", Unit.lowerKey)
end

function Unit:GetPlayerName()
	return GetPlayerName()
end

--first name only, what Forever characters used to be saved under
function Unit:GetLegacyPlayerName()
	return (UnitName("player"))
end

function Unit:GetUnitAddress(unit)
	if not Unit.realmKey then Unit:DoRealmCollection("GetUnitAddress") end

	local realmName = Unit:GetPlayerRealm()
	local playerName = GetPlayerName()

	if not unit then
		return realmName, playerName
	end

	local name, realm = strmatch(unit, REALM_SPLIT_PATTERN)
	local value = name or unit
	local guildName

	local pos = value:find(GUILD_MARK, 1, true)
	if pos and pos > 1 then
		guildName = value:sub(1, pos - 1)
	end

	return realm or realmName, guildName or unit, guildName and true
end

function Unit:GetPlayerInfo(bypassDebug)
	if not Unit.realmKey then Unit:DoRealmCollection("GetPlayerInfo") end

	local realmName = Unit:GetPlayerRealm()
	local playerName = GetPlayerName()
	local faction = UnitFactionGroup("player")
	local guildName, _, _, guildRealm = GetGuildInfo("player")

	local unit = {}
	unit.faction = faction
	unit.realm = realmName
	unit.name = playerName
	unit.money = GetPlayerMoney()
	unit.local_class_name, unit.class, unit.class_id = UnitClass("player")
	unit.local_race_name, unit.race, unit.race_id = UnitRace("player")
	--store Blizzard's race icon atlas so races we can't look up by name (Forever's Skyborne) still get an icon
	if C_PlayerInfo and C_PlayerInfo.GetPlayerCharacterData then
		local ok, charData = pcall(C_PlayerInfo.GetPlayerCharacterData)
		if ok and type(charData) == "table" and type(charData.createScreenIconAtlas) == "string" and charData.createScreenIconAtlas ~= "" then
			unit.race_atlas = charData.createScreenIconAtlas
		end
	end
	unit.guid = UnitGUID("player")
	unit.guild = guildName
	if unit.guild then
		if self:IsForeverRealm(realmName) then
			--Forever guilds belong to the ruleset, the same as the characters
			unit.guildrealm = realmName
		else
			--we need to check for Normalized realm names that will cause issues since they are missing spaces and hyphens and won't match GetRealmName()
			unit.guildrealm = self:GetTrueRealmName(guildRealm or realmName)
		end
	end
	unit.gender = UnitSex("player")

	unit.guild = unit.guild and (unit.guild .. GUILD_MARK)
	unit.realmKey = Unit.realmKey
	unit.rwsKey = Unit.rwsKey
	unit.lowerKey = Unit.lowerKey

	if not bypassDebug then
		Debug(BSYC_DL.TRACE, "GetPlayerInfo", playerName, realmName, faction, unit.class, unit.race, unit.guild, unit.guildrealm, guildRealm)
	end
	return unit
end

function Unit:CheckConnectedRealm(realm)
	if not realm then return false end
	if not Unit.realmKey then Unit:DoRealmCollection("CheckConnectedRealm") end

	-- Use NormalizeRealmSingle to get all forms at once, then check in order of specificity
	local cor, rws, lc = NormalizeRealmSingle(realm)

	if RealmChk_COR[cor] then return true end
	if RealmChk_RWS[rws] then return true end
	if RealmChk_LC[lc] then return true end

	return false
end

function Unit:GetTrueRealmName(realm)
	if not realm then return "--UNKNOWN--" end
	if not Unit.realmKey then Unit:DoRealmCollection("GetTrueRealmName") end

	--for some reason they occasionally return the Normalized realm name instead of the true realm name. (see ticket #285)
	--in these situations the guild realms don't match because they may have a space or hyphen or something
	--we need to do checks for this to ensure we get the appropriate realm name

	local cor, rws, lc = NormalizeRealmSingle(realm)

	-- Check in order: corrected realname, stripped, lowercase
	-- Early returns avoid unnecessary checks
	if RealmChk_COR[cor] then
		return cor
	end

	if RealmChk_RWS[rws] then
		return RealmChk_RWS[rws]
	end

	if RealmChk_LC[lc] then
		return RealmChk_LC[lc]
	end

	-- they must have a guild on another server. So return the unaltered realm
	return realm
end

function Unit:CompareRealms(sourceRealm, targetRealm)
	if not sourceRealm or not targetRealm then return false end
	if sourceRealm == targetRealm then return true end

	local sourceLC = strlower(sourceRealm)
	local targetLC = strlower(targetRealm)

	if sourceLC == targetLC then return true end

	return NormalizeRealmForCompare(sourceRealm) == NormalizeRealmForCompare(targetRealm)
end

function Unit:IsInBG()
	return GetNumBattlefieldScores and (GetNumBattlefieldScores() > 0) or false
end

function Unit:IsInArena()
	if not IsActiveBattlefieldArena then return false end
	return IsActiveBattlefieldArena() and true or false
end

function Unit:InCombatLockdown()
	return self:IsInBG()
		or self:IsInArena()
		or (InCombatLockdown and InCombatLockdown())
		or (UnitAffectingCombat and UnitAffectingCombat("player"))
		or (C_PetBattles and C_PetBattles.IsInBattle and C_PetBattles.IsInBattle())
end
