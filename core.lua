--[[
	core.lua
		Initiates the BagSync addon within Ace3, very important!

		BagSync - All Rights Reserved - (c) 2025
		License included with addon.
--]]

local BAGSYNC, BSYC = ... --grab the addon namespace
_G[BAGSYNC] = BSYC --add it to the global frame space, otherwise you won't be able to call it
local L = BSYC.L

local WOW_PROJECT_ID = _G.WOW_PROJECT_ID
local WOW_PROJECT_MAINLINE = _G.WOW_PROJECT_MAINLINE
local WOW_PROJECT_CLASSIC = _G.WOW_PROJECT_CLASSIC
local WOW_PROJECT_WRATH_CLASSIC = _G.WOW_PROJECT_WRATH_CLASSIC
local WOW_PROJECT_CAMELOT = _G.WOW_PROJECT_CAMELOT

--Get TOC version
--/dump select(4, GetBuildInfo())
--https://warcraft.wiki.gg/wiki/Template:API_LatestInterface

--use the ingame trace tool to debug stuff
--/etrace or /eventtrace

--Dump tables DevTools_Dump({ table }) or DevTools_Dump(table)

--WoW Forever runs the retail client, but has its own project ID (WOW_PROJECT_CAMELOT = 18).
--Checked a few different ways in case Blizzard renames or renumbers it.  Early beta builds reported MAINLINE with a 1.x interface.
local TOC_VERSION = select(4, GetBuildInfo())
local function DetectForever()
	if WOW_PROJECT_CAMELOT ~= nil and WOW_PROJECT_ID == WOW_PROJECT_CAMELOT then return true end
	if WOW_PROJECT_ID == 18 then return true end

	local isRetailInterface = type(TOC_VERSION) ~= "number" or TOC_VERSION >= 100000
	if isRetailInterface then return false end

	local C_GameRules, C_PlayerInfo = _G.C_GameRules, _G.C_PlayerInfo
	if (C_GameRules and type(C_GameRules.GetForeverExperiencePreset) == "function")
		or (C_PlayerInfo and type(C_PlayerInfo.ShouldDisplaySurname) == "function") then
		return true
	end

	return WOW_PROJECT_ID == WOW_PROJECT_MAINLINE
end
BSYC.IsForever = DetectForever()

--IsRetail means the retail client/API, so it stays true on Forever.  Use IsForever only for game content differences.
BSYC.IsRetail = (WOW_PROJECT_ID == WOW_PROJECT_MAINLINE) or BSYC.IsForever
BSYC.IsClassic = WOW_PROJECT_ID == WOW_PROJECT_CLASSIC
BSYC.IsWLK_C = WOW_PROJECT_ID == WOW_PROJECT_WRATH_CLASSIC

BSYC.DEFAULT_FONT_NAME = BSYC.DEFAULT_FONT_NAME or "Friz Quadrata TT"
BSYC.TOOLTIP_CACHE_MAX = BSYC.TOOLTIP_CACHE_MAX or 1000
BSYC.DEFAULT_ALLOW_LIST = BSYC.DEFAULT_ALLOW_LIST or {
	bag = true,
	bank = true,
	reagents = true,
	equip = true,
	mailbox = true,
	void = true,
	auction = true,
	warband = true,
}
--the order storage locations are shown in the UI and filters, any extra keys in DEFAULT_ALLOW_LIST get added to the end
BSYC.DEFAULT_ALLOW_LIST_ORDER = BSYC.DEFAULT_ALLOW_LIST_ORDER or {
	"bag",
	"bank",
	"reagents",
	"equip",
	"mailbox",
	"void",
	"auction",
	"warband",
}
BSYC.__defaultAllowListKeys = BSYC.__defaultAllowListKeys or nil
BSYC.__defaultAllowListKeysWithGuild = BSYC.__defaultAllowListKeysWithGuild or nil

function BSYC:GetDefaultAllowListKeys(includeGuild)
	-- Returns an ordered list of storage keys for UI/search filters.
	-- We cannot rely on pairs(DEFAULT_ALLOW_LIST) order, so this uses
	-- DEFAULT_ALLOW_LIST_ORDER as a stable base and then appends any
	-- additional keys that might be added in the future.
	-- includeGuild inserts "guild" before "warband" to match legacy UI order.
	local cache = includeGuild and self.__defaultAllowListKeysWithGuild or self.__defaultAllowListKeys
	if cache then return cache end

	local list = {}
	local seen = {}
	for i = 1, #self.DEFAULT_ALLOW_LIST_ORDER do
		local key = self.DEFAULT_ALLOW_LIST_ORDER[i]
		if self.DEFAULT_ALLOW_LIST[key] then
			list[#list + 1] = key
			seen[key] = true
		end
	end

	for k in pairs(self.DEFAULT_ALLOW_LIST) do
		if not seen[k] then
			list[#list + 1] = k
			seen[k] = true
		end
	end

	if includeGuild and not seen.guild then
		local insertAt = #list + 1
		for i = 1, #list do
			if list[i] == "warband" then
				insertAt = i
				break
			end
		end
		table.insert(list, insertAt, "guild")
	end

	if includeGuild then
		self.__defaultAllowListKeysWithGuild = list
	else
		self.__defaultAllowListKeys = list
	end
	return list
end

-- centralized API compatibility table (preserves fallbacks for older clients like classic)
BSYC.API = BSYC.API or {}
local getContainerNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local getContainerItemInfo = (C_Container and C_Container.GetContainerItemInfo) or GetContainerItemInfo
BSYC.API.GetContainerNumSlots = getContainerNumSlots
BSYC.API.GetContainerItemInfo = getContainerItemInfo
BSYC.API.GetAddOnMetadata = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
BSYC.API.IsAddOnLoaded = (C_AddOns and C_AddOns.IsAddOnLoaded) or IsAddOnLoaded
BSYC.API.GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
BSYC.API.GetItemCount = (C_Item and C_Item.GetItemCount) or GetItemCount
-- WoW Forever (16001) runs the 12.x API without the deprecation fallbacks, so the old globals are nil there
BSYC.API.GetItemQualityColor = (C_Item and C_Item.GetItemQualityColor) or GetItemQualityColor
BSYC.API.IsEquippableItem = (C_Item and C_Item.IsEquippableItem) or IsEquippableItem
BSYC.API.GetDetailedItemLevelInfo = (C_Item and C_Item.GetDetailedItemLevelInfo) or GetDetailedItemLevelInfo
BSYC.API.GetSpellInfo = (C_Spell and C_Spell.GetSpellInfo) or GetSpellInfo
BSYC.API.GetSpellLink = (C_Spell and C_Spell.GetSpellLink) or GetSpellLink
BSYC.API.GetRecipeInfo = (C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo) or nil
BSYC.API.GetCurrencyInfo = (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyInfo) or GetCurrencyInfo
BSYC.API.GetCurrencyListSize = (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyListSize) or GetCurrencyListSize
BSYC.API.GetCurrencyListInfo = (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyListInfo) or GetCurrencyListInfo
BSYC.API.GetCurrencyListLink = (C_CurrencyInfo and C_CurrencyInfo.GetCurrencyListLink) or GetCurrencyListLink
BSYC.API.ExpandCurrencyList = (C_CurrencyInfo and C_CurrencyInfo.ExpandCurrencyList) or ExpandCurrencyList
BSYC.API.LoadAddOn = (C_AddOns and C_AddOns.LoadAddOn) or LoadAddOn
-- normalize container item link + count across Classic/Retail
BSYC.API.GetContainerItemLinkCount = function(bagID, slotID)
	if not getContainerItemInfo then return nil, nil end
	local info, count, _, _, _, _, link = getContainerItemInfo(bagID, slotID)
	if type(info) == "table" then
		link = info.hyperlink
		count = info.stackCount or 1
	end
	return link, count, info
end

BSYC.IsBankTabsActive = Enum.BagIndex.CharacterBankTab_1 ~= nil

--grab every numbered BagIndex entry (CharacterBankTab_1..N), retail and Forever have a different amount of tabs
local function CollectBagIndexTabs(prefix)
	local list = {}
	local bagIndex = Enum and Enum.BagIndex
	if not bagIndex then return list end
	local i = 1
	while bagIndex[prefix..i] do
		list[i] = bagIndex[prefix..i]
		i = i + 1
	end
	return list
end

if BSYC.IsBankTabsActive then
	local bankTabs = CollectBagIndexTabs("CharacterBankTab_")
	BSYC.BankTabIndex = {
		first = bankTabs[1],
		last = bankTabs[#bankTabs],
		count = #bankTabs,
	}
	--WoW Forever puts actual bags into the bank tab slots (Characterbanktab), retail bank tabs are not bags
	BSYC.IsBankBagSlotsActive = (Enum.BagIndex.Characterbanktab and C_Bank and C_Bank.ShouldUsePlayerBagsInBank) and true or false
end
BSYC.IsReagentBagActive = (Constants.InventoryConstants.NumReagentBagSlots or 0) > 0

--modules the client doesn't support (void storage, guild bank, etc..) are only turned off for the session.
--the saved tracking option is left alone, so they come back on their own if the client ever supports them.
BSYC.unavailable = BSYC.unavailable or {}

function BSYC:SetupTracking()
	self.tracking = setmetatable({}, {
		__index = function(_, key)
			if BSYC.unavailable[key] then return false end
			local saved = BSYC.options and BSYC.options.tracking
			return saved and saved[key]
		end,
		__newindex = function(_, key, value)
			BSYC.options.tracking[key] = value
		end,
	})
end

function BSYC:SetModuleUnavailable(key)
	self.unavailable[key] = true
	--older versions saved false here, clear it so the default is used again if the module becomes available
	local saved = self.options and self.options.tracking
	if saved and saved[key] == false then
		saved[key] = nil
	end
end

--Classic Era and Anniversary still use the old auction house, even though the client has the C_AuctionHouse functions
local function IsLegacyAuctionHouse()
	if not C_AuctionHouse or not C_AuctionHouse.GetNumOwnedAuctions then return true end
	if type(IsUsingLegacyAuctionClient) == "function" then
		local ok, isLegacy = pcall(IsUsingLegacyAuctionClient)
		if ok then return isLegacy and true or false end
	end
	return false
end
BSYC.IsLegacyAH = IsLegacyAuctionHouse()

--hasWarbandAPI means the client has the warband bank system, isWarbandActive means it can actually be used.
--WoW Forever has the whole account bank API but it's locked, Blizzard only shows it when CanViewBank(Account) is true.
BSYC.hasWarbandAPI = (C_Container and C_Container.SortAccountBankBags and Enum and Enum.BagIndex and Enum.BagIndex.AccountBankTab_1
	and C_Bank and C_Bank.FetchPurchasedBankTabData) and true or false

local function IsAccountBankUsable()
	local accountType = Enum and Enum.BankType and Enum.BankType.Account
	if not accountType or not C_Bank then return false end
	if C_Bank.CanViewBank then
		local ok, canView = pcall(C_Bank.CanViewBank, accountType)
		if ok and canView == true then return true end
	end
	if C_Bank.FetchNumPurchasedBankTabs then
		local ok, numTabs = pcall(C_Bank.FetchNumPurchasedBankTabs, accountType)
		if ok and type(numTabs) == "number" and numTabs > 0 then return true end
	end
	return false
end

--checked again at login and when the bank opens, the bank data isn't always ready when we first load
function BSYC:RefreshWarbandState(source)
	local active = self.hasWarbandAPI
	if active and self.IsForever then
		active = IsAccountBankUsable()
	end
	if active ~= self.isWarbandActive and self.DEBUG then
		self.DEBUG(BSYC_DL and BSYC_DL.INFO or 2, "Core", "RefreshWarbandState", source, active)
	end
	self.isWarbandActive = active
	return active
end
BSYC:RefreshWarbandState("load")

--increment forceDBReset to reset the ENTIRE db forcefully
local forceDBReset = 3

BSYC.FakePetCode = 10000000000
BSYC_DL = {
	DEBUG = 1,
	INFO = 2,
	TRACE = 3,
	WARN = 4,
	FINE = 5,
	SL1 = 6,
	SL2 = 7,
	SL3 = 8,
	SL4 = 9,
	SL5 = 10,
}

local debugDefaults = {
	enable = false,
	cache = false,
	DEBUG = false,
	INFO = true,
	TRACE = true,
	WARN = false,
	FINE = false,
	SL1 = false,
	SL2 = false,
	SL3 = false,
	SL4 = false,
	SL5 = false,
}

if BSYC.hasWarbandAPI then
	local warbandTabs = CollectBagIndexTabs("AccountBankTab_")
	local warbandBags = {}
	for tabID, bagID in ipairs(warbandTabs) do
		warbandBags[bagID] = tabID
	end
	BSYC.WarbandIndex = {
		tabs = warbandTabs,
		bags = warbandBags,
	}
end

StaticPopupDialogs["BAGSYNC_RESETDATABASE"] = {
	text = L.ResetDBInfo,
	button1 = L.Yes,
	button2 = L.No,
	OnAccept = function()
		BagSyncDB = { ["forceDBReset§"] = forceDBReset }
		ReloadUI()
	end,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
}

StaticPopupDialogs["BAGSYNC_RESETDB_INFO"] = {
	text = L.DatabaseReset,
	button1 = OKAY,
	button2 = nil,
	timeout = 0,
	OnAccept = function()
	end,
	OnCancel = function()
	end,
	whileDead = 1,
	hideOnEscape = 1,
}

StaticPopupDialogs["BAGSYNC_RELOADUI"] = {
	text = L.AddonCompartmentReloadMsg,
	button1 = OKAY,
	button2 = nil,
	timeout = 0,
	whileDead = 1,
	hideOnEscape = 1,
}

function BSYC:ShowReloadUIPopup()
	if StaticPopup_Show then
		StaticPopup_Show("BAGSYNC_RELOADUI")
	end
end

function BSYC.DEBUG(level, sName, ...)
	if not BSYC.options or not BSYC.options.debug or not BSYC.options.debug.enable then return end

	local Debug = BSYC:GetModule("Debug")
	if not Debug then return end

	Debug:AddMessage(level, sName, ...)
end

local function Debug(level, ...)
	BSYC.DEBUG(level, "CORE", ...)
end

-- literal marker helper (no Lua patterns)
local function hasMark(s, mark)
    return type(s) == "string" and s:find(mark, 1, true) ~= nil
end
BSYC.hasMark = hasMark

--use /framestack to debug windows and show tooltip information
--if you press SHIFT while doing the above command it gives you a bit more information

-- Mouse focus compatibility: some clients provide GetMouseFocus() (single region),
-- others provide GetMouseFoci() (returns ScriptRegion[]).  Normalize to a single region.
function BSYC.GMF()
	if type(_G.GetMouseFocus) == "function" then
		return _G.GetMouseFocus()
	end
	if type(_G.GetMouseFoci) == "function" then
		local regions = _G.GetMouseFoci()
		if type(regions) == "table" then
			return regions[1]
		end
	end
	return nil
end

-- Unified hover check used throughout scroll lists.  Prefer IsMouseOver() when available.
function BSYC:IsMouseOver(frame)
	if not frame then return false end
	if type(frame.IsMouseOver) == "function" then
		local ok, res = pcall(frame.IsMouseOver, frame)
		if ok then
			return not not res
		end
	end
	return self.GMF and (self.GMF() == frame) or false
end

-----------------------------------------------------------------
---
--this is only for hash tables that aren't indexed with 1,2,3,4 etc.. but use custom index keys
--if you are using table.insert() or tables that are indexed with numbers then use # instead for table length.  #table as example
function BSYC:GetHashTableLen(tbl)
	local count = 0
	for _ in pairs(tbl) do
		count = count + 1
	end
	return count
end

function BSYC:CopyArray(src)
	if type(src) ~= "table" then return {} end
	local out = {}
	for i = 1, #src do
		out[i] = src[i]
	end
	return out
end

function BSYC:OpenConfig()
	if InCombatLockdown and InCombatLockdown() then return false end

	local addonCategoryName = "BagSync"

	if _G.Settings and type(_G.Settings.OpenToCategory) == "function" then
		local category = self.settingsCategory
		if not category and self.ConfigDialog and type(self.ConfigDialog._settingsCategories) == "table" then
			category = self.ConfigDialog._settingsCategories[addonCategoryName]
		end

		local categoryID
		if type(category) == "number" then
			categoryID = category
		elseif type(category) == "table" then
			if type(category.GetID) == "function" then
				categoryID = category:GetID()
			elseif type(category.GetCategoryID) == "function" then
				categoryID = category:GetCategoryID()
			elseif type(category.ID) == "number" then
				categoryID = category.ID
			elseif type(category.id) == "number" then
				categoryID = category.id
			end
		end

		if categoryID ~= nil then
			if pcall(_G.Settings.OpenToCategory, categoryID) then return true end
		end

		-- Some older clients accepted an addon name string here; keep as a last resort.
		if pcall(_G.Settings.OpenToCategory, addonCategoryName) then return true end
	end

	if _G.InterfaceOptionsFrame_OpenToCategory then
		if not self.IsRetail and _G.InterfaceOptionsFrame then
			-- required on some clients to ensure panels are created before opening
			_G.InterfaceOptionsFrame:Show()
		end

		local panel = self.blizzPanel or self.aboutPanel
		if panel then
			return pcall(_G.InterfaceOptionsFrame_OpenToCategory, panel)
		end
	end

	return false
end


function BSYC:DecodeOpts(tblString, mergeOpts)
	--Example = "petdata=245:12:4:5:3|auction=124567|foo=bar|tickle=elmo|test=12:3:4|forthe=horde"
	local t = mergeOpts or {}
	if type(tblString) ~= "string" or tblString == "" then return t end

	for k, v in tblString:gmatch("([^=|]+)=([^|]*)") do
		-- Only overwrite if we don't have an existing value; we don't want to overwrite any mergeOpts values that are newer.
		if t[k] == nil then
			t[k] = v
		end
	end

	return t
end

function BSYC:EncodeOpts(tbl, link, removeOpts)
	if not tbl then return end
	--To Remove Opts: (example) BSYC:EncodeOpts(qOpts, link, {gtab=true})
	if removeOpts ~= nil and type(removeOpts) ~= "table" then
		removeOpts = nil
	end

	if link then
		--when doing the split, make sure to merge our table
		local xLink, xCount, xOpts = self:Split(link, nil, tbl)

		if xLink then
			xCount = tonumber(xCount) or 1

			local parts = {}
			for k, v in pairs(xOpts) do
				if not removeOpts or not removeOpts[k] then
					parts[#parts + 1] = k .. "=" .. tostring(v)
				end
			end

			if #parts > 0 then
				return xLink .. ";" .. xCount .. ";" .. table.concat(parts, "|")
			end
			return xLink .. ";" .. xCount
		end

		--this is an invalid ParseItemLink, return empty string
		return
	end

	local parts = {}
	for k, v in pairs(tbl) do
		parts[#parts + 1] = k .. "=" .. tostring(v)
	end

	if #parts > 0 then
		return table.concat(parts, "|")
	end

end

function BSYC:Split(dataStr, skipOpts, mergeOpts)
	if not dataStr then return nil, nil, nil end

	if type(dataStr) == "number" then
		dataStr = tostring(dataStr)
	end
	if type(dataStr) ~= "string" or dataStr == "" then
		return nil, nil, nil
	end

	local qLink, qCount, qOpts = strsplit(";", dataStr, 3)
	if not qLink or qLink == "" then
		return nil, nil, nil
	end

	--only do Opts functions if we need too, otherwise just return the link and count
	if not skipOpts or mergeOpts then
		return qLink, tonumber(qCount) or qCount, self:DecodeOpts(qOpts, mergeOpts) or {}
	end

	return qLink, tonumber(qCount) or qCount, nil
end

function BagSync_ShowWindow(windowName)
	if windowName == "Professions" and not BSYC.tracking.professions then return end
	if windowName == "Currency" and not BSYC.tracking.currency then return end

	if BSYC:GetModule(windowName).frame:IsVisible() then
		BSYC:GetModule(windowName).frame:Hide()
	else
		BSYC:GetModule(windowName).frame:Show()
	end
end

--C_Spell.GetSpellInfo returns a table, the old global GetSpellInfo returns name, rank, icon.  Returns name and icon for both.
function BSYC:GetSpellNameIcon(spell)
	local getSpellInfo = self.API.GetSpellInfo
	if not spell or not getSpellInfo then return end
	local info, _, icon = getSpellInfo(spell)
	if type(info) == "table" then
		return info.name, info.iconID
	end
	return info, icon
end

local UNKNOWN_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

--Returns recipeID, name, icon and link type for a saved recipe.
--Classic recipes are saved as "id:type" (enchant uses a spellID, everything else an itemID), Retail recipes are a spellID.
function BSYC:GetRecipeDisplay(recipeStr, isClassic)
	if isClassic then
		local numericID, linkType = recipeStr:match("^(%d+):(%w+)$")
		local recipeID = tonumber(numericID) or tonumber(recipeStr)
		local name, icon
		if linkType == "enchant" then
			name, icon = self:GetSpellNameIcon(recipeID)
		elseif recipeID then
			local itemName, _, _, _, _, _, _, _, _, itemIcon = self.API.GetItemInfo(recipeID)
			name, icon = itemName, itemIcon
		end
		return recipeID, name, icon or UNKNOWN_ICON, linkType
	end

	local recipeID = tonumber(recipeStr)
	local getRecipeInfo = self.API.GetRecipeInfo
	local recipeInfo = recipeID and getRecipeInfo and getRecipeInfo(recipeID)
	if recipeInfo and recipeInfo.name then
		return recipeID, recipeInfo.name, recipeInfo.icon or UNKNOWN_ICON
	end
	local name, icon = self:GetSpellNameIcon(recipeID)
	return recipeID, name, icon or UNKNOWN_ICON
end

--Reads what makes one copy of an item different from another with the same itemID:
--bonusIDs (Retail, "id:id:id") and the random suffix (Classic "of the Monkey" items, "suffixID" or "suffixID:uniqueID").
--Also works on the old saved format (12345::::::::::::3:6652:1498:8767) when "item:" is added in front of it.
function BSYC:GetItemVariant(link)
	if type(link) ~= "string" then return end
	local itemString = link:match("item:([%-%d:]+)")
	if not itemString then return end

	--item:itemID:enchantID:gem1:gem2:gem3:gem4:suffixID:uniqueID:linkLevel:specID:modifiersMask:itemContext:numBonusIDs:bonusID1...
	local parts = { strsplit(":", itemString) }

	local bonus
	local numBonus = tonumber(parts[13])
	if numBonus and numBonus > 0 then
		local bonusIDs = {}
		for i = 14, 13 + numBonus do
			local bonusID = tonumber(parts[i])
			if not bonusID then break end
			bonusIDs[#bonusIDs + 1] = bonusID
		end
		if #bonusIDs > 0 then
			bonus = table.concat(bonusIDs, ":")
		end
	end

	local suffix
	local suffixID = tonumber(parts[7])
	if suffixID and suffixID ~= 0 then
		--negative suffixes scale their stats by the uniqueID, so that has to be kept with it
		local uniqueID = tonumber(parts[8])
		suffix = (suffixID < 0 and uniqueID) and (suffixID .. ":" .. uniqueID) or tostring(suffixID)
	end

	return bonus, suffix
end

function BSYC:GetItemBonusIDs(link)
	return (self:GetItemVariant(link))
end

--Builds an item link from a saved itemID and its bonus/suffix options, used to show the exact item in the Details window
function BSYC:GetVariantItemLink(itemID, bonus, suffix)
	if not itemID then return end
	if type(bonus) ~= "string" or bonus == "" then bonus = nil end
	if type(suffix) ~= "string" or suffix == "" then suffix = nil end
	if not bonus and not suffix then return end

	local suffixID, uniqueID
	if suffix then
		suffixID, uniqueID = strsplit(":", suffix)
	end

	local link = "item:" .. itemID .. string.rep(":", 6) .. (suffixID or "")
	if uniqueID or bonus then
		link = link .. ":" .. (uniqueID or "")
	end
	if bonus then
		local numBonus = select("#", strsplit(":", bonus))
		link = link .. string.rep(":", 5) .. numBonus .. ":" .. bonus
	end
	return link
end

--Returns the base itemID, with ";count" added when the count is more than 1.
--Items are always saved and counted by their base itemID.  If the item has bonusIDs or a random suffix they are saved as options
--(bonus=, suffix=) for that one item, only the Details window uses them to show the differences between items with the same itemID.
BSYC.__parseCache = BSYC.__parseCache or {}
BSYC.__parseCacheSize = BSYC.__parseCacheSize or 0

local MAX_PARSE_CACHE = 5000

function BSYC:ParseItemLink(link, count)
	if not link then return end
	if not count then count = 1 end

	if type(link) == "number" then
		link = tostring(link)
	end

	-- hard cap protection (defensive)
	if next(self.__parseCache) and self.__parseCacheSize > MAX_PARSE_CACHE then
		wipe(self.__parseCache)
		self.__parseCacheSize = 0
	end

	local cacheKey = link .. ";" .. tostring(count)

	-- fast path
	local cached = self.__parseCache[cacheKey]
	if cached then
		return cached
	end

	-- database entry short-circuit
	local qLink, qCount = self:Split(link, true)
	if qLink and qCount then
		return link
	end

	-- battle pet handling
	if link:find("battlepet:", 1, true) then
		local parsed = self:CreateFakeID(link, count)
		if parsed then
			self.__parseCache[cacheKey] = parsed
			self.__parseCacheSize = self.__parseCacheSize + 1
		end
		return parsed
	end

	-- mythic keystone handling
	-- Keystones are NOT item links.  Blizzard uses its own |Hkeystone: link type for them.
	-- Example: |cffa335ee|Hkeystone:180653:507:10:10:9:160:0|h[Keystone: Ara-Kara, City of Echoes (10)]|h|r
	-- (itemID:challengeModeID:level:affix1:affix2:affix3:affix4)
	-- Without this, the link falls through to GetShortItemID() and we end up storing the entire
	-- raw hyperlink in the DB as if it were an itemID, which nothing downstream can resolve.
	if link:find("Hkeystone:", 1, true) or link:find("^keystone:") then
		local parsed = self:CreateKeystoneID(link, count)
		if parsed then
			self.__parseCache[cacheKey] = parsed
			self.__parseCacheSize = self.__parseCacheSize + 1
			return parsed
		end
	end

	local shortID = self:GetShortItemID(link)
	local skipCache = false

	-- profession frame bug workaround, the old TradeSkillFrame sometimes hands out item:0 links
	if shortID and tonumber(shortID) == 0 and TradeSkillFrame then
		--item:0 is the same for every broken link, so never cache what we resolve it to
		skipCache = true
		local focusObj = self.GMF and self.GMF()
		local focus = (focusObj and focusObj.GetName and focusObj:GetName()) or nil
		local recipeIndex = TradeSkillFrame.selectedSkill
		local fixedLink

		if focus == "TradeSkillSkillIcon" then
			local getItemLink = _G.GetTradeSkillItemLink or (C_TradeSkillUI and C_TradeSkillUI.GetRecipeItemLink)
			fixedLink = getItemLink and recipeIndex and getItemLink(recipeIndex)
		else
			local reagentIndex = type(focus) == "string" and tonumber(focus:match("TradeSkillReagent(%d+)"))
			local getReagentLink = _G.GetTradeSkillReagentItemLink or (C_TradeSkillUI and C_TradeSkillUI.GetRecipeReagentItemLink)
			fixedLink = reagentIndex and getReagentLink and recipeIndex and getReagentLink(recipeIndex, reagentIndex)
		end

		if fixedLink then
			link = fixedLink
			shortID = self:GetShortItemID(link)
		end
	end

	local bonus, suffix = self:GetItemVariant(link)

	link = shortID
	if not link then return end

	if bonus or suffix then
		local opts = (bonus and "bonus=" .. bonus) or ""
		if suffix then
			opts = (bonus and (opts .. "|") or "") .. "suffix=" .. suffix
		end
		link = link .. ";" .. count .. ";" .. opts
	elseif count > 1 then
		link = link .. ";" .. count
	end

	if not skipCache then
		self.__parseCache[cacheKey] = link
		self.__parseCacheSize = self.__parseCacheSize + 1
	end

	return link
end


--Returns the itemID and the keystone data string (challengeModeID:level:affix1:affix2:affix3:affix4)
--https://warcraft.wiki.gg/wiki/Hyperlinks#keystone
function BSYC:ParseKeystoneLink(link)
	if not link then return end
	if type(link) == "number" then return end

	local data = link:match("Hkeystone:([%d:]+)") or link:match("^keystone:([%d:]+)")
	if not data then return end

	local itemID, keyData = data:match("^(%d+):(.+)$")
	if not itemID then
		itemID = data:match("^(%d+)")
	end
	if not itemID then return end

	--strip any trailing colons so we don't store junk
	if keyData then
		keyData = keyData:gsub(":+$", "")
		if keyData == "" then keyData = nil end
	end

	return itemID, keyData
end

function BSYC:IsKeystoneLink(link)
	if not link or type(link) ~= "string" then return false end
	return (link:find("Hkeystone:", 1, true) or link:find("^keystone:")) and true or false
end

--Store keystones the same way we store battle pets: a real itemID plus the extra data in the Opts blob.
--This keeps the DB numeric (searchable, cacheable, tooltip friendly) while preserving the dungeon/level/affixes.
function BSYC:CreateKeystoneID(link, count)
	local itemID, keyData = self:ParseKeystoneLink(link)
	if not itemID then return end
	if not count or count < 1 then count = 1 end

	Debug(BSYC_DL.INFO, "CreateKeystoneID", itemID, keyData, link)

	if keyData then
		local encodeStr = self:EncodeOpts({keystone=keyData})
		if encodeStr then
			return itemID..";"..count..";"..encodeStr
		end
	end

	if count > 1 then
		return itemID..";"..count
	end
	return itemID
end

function BSYC:CreateFakeID(link, count, speciesID, level, breedQuality, maxHealth, power, speed, name)
	if not BattlePetTooltip then return end
	Debug(BSYC_DL.DEBUG, "CreateFakeID", link, count, speciesID, level, breedQuality, maxHealth, power, speed, name)
	--https://github.com/tomrus88/BlizzardInterfaceCode/blob/8633e552f3335b8c66b1fbcea6760a5cd8bcc06b/Interface/FrameXML/BattlePetTooltip.lua
	--this does not work with 82800 pet cages, it will return nil
	--local speciesID, level, breedQuality, maxHealth, power, speed, name = BattlePetToolTip_UnpackBattlePetLink(battlePetLink)

	local petData

	if link and not speciesID then
		local linkType, linkOptions = LinkUtil.ExtractLink(link)
		if linkType ~= "battlepet" then return end
		--speciesID, level, breedQuality, maxHealth, power, speed, name
		speciesID = linkOptions:match("(%d+):")
		petData = linkOptions:match("%d+:%d+:%d+:%d+:%d+:%d+")
	end

	--either pass the link or speciesID
	if speciesID then
		if not petData then
			petData = strjoin(":", speciesID, level or 0, breedQuality or 0, maxHealth or 0, power or 0, speed or 0)
		end
		--we do this so as to not interfere with standard itemid's.  Example a speciesID can be 1345 but there is a real item with itemID 1345.
		--to compensate for this we will use a ridiculous number to avoid conflicting with standard itemid's
		local fakePetID = BSYC.FakePetCode + (speciesID * 100000)

		if fakePetID then
			if not count then count = 1 end
			Debug(BSYC_DL.INFO, "FakeID [Created]", speciesID, link, name, fakePetID)
			local encodeStr = self:EncodeOpts({petdata=petData})
			if encodeStr then
				return fakePetID..";"..count..";"..encodeStr
			end
		end
	end
end

function BSYC:IsBattlePetFakeID(fakeID)
	if not fakeID or not tonumber(fakeID) then return false end
	fakeID = tonumber(fakeID)

	if fakeID >= BSYC.FakePetCode then
		return true
	end
	return false
end

function BSYC:FakeIDToSpeciesID(fakeID)
	if not fakeID or not tonumber(fakeID) then return end
	fakeID = tonumber(fakeID)

	if fakeID >= BSYC.FakePetCode then
		fakeID = (fakeID - BSYC.FakePetCode) / 100000
		return fakeID
	end
end

function BSYC:GetShortItemID(link)
  if not link then return end
  if type(link) == "number" then link = tostring(link) end

  if link:find("battlepet:", 1, true) then
    link = BSYC:CreateFakeID(link) -- may return nil if BattlePetTooltip missing
    if not link then return end
  end

  --keystones use their own link type (|Hkeystone:itemID:...), so item:(%d+): will never match them
  local keystoneID = link:match("Hkeystone:(%d+)") or link:match("^keystone:(%d+)")
  if keystoneID then return keystoneID end

  local shortID = link:match("item:(%d+):")
      or link:match("^(%d+):")
      or (strsplit(";", link))
      or link

  --Never hand back a raw hyperlink as if it were an itemID.  If we get here with one it's a link
  --type we don't understand yet, and letting it through poisons the DB and the item cache.
  if type(shortID) == "string" and (shortID:find("|H", 1, true) or shortID:find("|c", 1, true)) then
    Debug(BSYC_DL.WARN, "GetShortItemID-UnknownLinkType", link)
    return
  end

  return shortID
end

function BSYC:GetShortCurrencyID(link)
  if not link then return end
  if type(link) == "number" then link = tostring(link) end

  local id = link:match("currency:(%d+):") or link:match("currency:(%d+)$") or link:match("^(%d+):") or link
  return tonumber(id)
end


function BSYC:SetDefaults(category, defaults)
	local dbObj = BagSyncDB["options§"]
	if category and dbObj[category] == nil then dbObj[category] = {} end

	for k, v in pairs(defaults) do
		if category and dbObj[category][k] == nil then
			dbObj[category][k] = v
		elseif not category and dbObj[k] == nil then
			dbObj[k] = v
		end
	end
end

--- -------------------
--- FONT stuff
--- -------------------

function BSYC:GetLibSharedMedia()
	local function tryLoadLib()
		if self.__lsmLoadAttempted then return end
		self.__lsmLoadAttempted = true

		local loadAddon = BSYC.API and BSYC.API.LoadAddOn
		if type(loadAddon) == "function" then
			pcall(loadAddon, "LibSharedMedia-3.0")
		end
	end

	local libStub = _G.LibStub
	if type(libStub) ~= "table" and type(libStub) ~= "function" then
		tryLoadLib()
		libStub = _G.LibStub
		if type(libStub) ~= "table" and type(libStub) ~= "function" then return nil end
	end

	local ok, sml = pcall(libStub, "LibSharedMedia-3.0", true)
	if not ok or not sml then
		tryLoadLib()
		ok, sml = pcall(libStub, "LibSharedMedia-3.0", true)
		if not ok or not sml then return nil end
	end
	if type(sml.List) ~= "function" or type(sml.Fetch) ~= "function" then return nil end

	local mtFont = (sml.MediaType and sml.MediaType.FONT) or "font"
	return sml, mtFont
end

function BSYC:GetBlizzardFontMap()
	if self.__blizzFontMap then return self.__blizzFontMap end

	local map = {}

	local function add(name, path)
		if type(name) ~= "string" or name == "" then return end
		if type(path) ~= "string" or path == "" then return end
		local p = path:lower()
		if not (p:find("%.ttf$") or p:find("%.otf$")) then return end
		map[name] = path
	end

	add("Friz Quadrata TT", _G.STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF")
	add("Arial Narrow", "Fonts\\ARIALN.TTF")
	add("Skurri", "Fonts\\SKURRI.TTF")
	add("Morpheus", "Fonts\\MORPHEUS.TTF")

	-- Add known Blizzard font globals (locale-dependent).
	local knownGlobals = {
		"STANDARD_TEXT_FONT",
		"UNIT_NAME_FONT",
		"DAMAGE_TEXT_FONT",
		"NAMEPLATE_FONT",
		"CHAT_FONT",
		"RAID_WARNING_FONT",
		"SYSTEM_FONT_NAME",
	}
	for i = 1, #knownGlobals do
		local varName = knownGlobals[i]
		add("Blizzard: " .. varName, _G[varName])
	end

	-- Best-effort scan for additional *_FONT globals.
	for k, v in pairs(_G) do
		if type(k) == "string" and k:find("_FONT$") and type(v) == "string" then
			add("Blizzard: " .. k, v)
		end
	end

	self.__blizzFontMap = map
	self.__blizzFontList = nil
	return map
end

function BSYC:GetBlizzardFontList()
	if self.__blizzFontList then return self.__blizzFontList end

	local map = self:GetBlizzardFontMap()
	local list = {}
	local seen = {}

	local function push(name)
		if name and map[name] and not seen[name] then
			seen[name] = true
			list[#list + 1] = name
		end
	end

	-- Keep the traditional list first.
	push("Friz Quadrata TT")
	push("Arial Narrow")
	push("Skurri")
	push("Morpheus")

	local rest = {}
	for name in pairs(map) do
		if not seen[name] then
			rest[#rest + 1] = name
		end
	end

	table.sort(rest, function(a, b)
		return a:lower() < b:lower()
	end)

	for i = 1, #rest do
		push(rest[i])
	end

	self.__blizzFontList = list
	return list
end

function BSYC:GetFontPathOrNil(fontName)
	if type(fontName) ~= "string" or fontName == "" then return nil end

	local sml, mtFont = self:GetLibSharedMedia()
	if sml then
		local path = sml:Fetch(mtFont, fontName, true)
		if type(path) == "string" and path ~= "" then return path end
		return nil
	end

	return self:GetBlizzardFontMap()[fontName]
end

function BSYC:GetFontPath(fontName)
	return self:GetFontPathOrNil(fontName)
		or self:GetFontPathOrNil(self.DEFAULT_FONT_NAME)
		or _G.STANDARD_TEXT_FONT
		or "Fonts\\FRIZQT__.TTF"
end

function BSYC:GetAvailableFontNames()
	local list

	local sml, mtFont = self:GetLibSharedMedia()
	if sml then
		local ok, res = pcall(sml.List, sml, mtFont)
		if ok and type(res) == "table" and #res > 0 then
			list = self:CopyArray(res)
		end
	end

	if not list then
		list = self:GetBlizzardFontList()
	end

	local hasDefault = false
	for _, name in ipairs(list) do
		if name == self.DEFAULT_FONT_NAME then
			hasDefault = true
			break
		end
	end
	if not hasDefault then
		table.insert(list, 1, self.DEFAULT_FONT_NAME)
	end

	return list
end

function BSYC:CreateFonts()
	if not BSYC.options then return end

	local flags = ""
	if BSYC.options.extTT_FontMonochrome and BSYC.options.extTT_FontOutline ~= "NONE" then
		flags = "MONOCHROME,"..BSYC.options.extTT_FontOutline
	elseif BSYC.options.extTT_FontMonochrome then
		flags = "MONOCHROME"
	elseif BSYC.options.extTT_FontOutline ~= "NONE" then
		flags = BSYC.options.extTT_FontOutline
	end
	BSYC.__fontFlags = flags

	local fontObject = BSYC.__font or CreateFont("BagSyncExtTT_Font")

	local fontName = BSYC.options.extTT_Font or BSYC.DEFAULT_FONT_NAME
	if not BSYC:GetFontPathOrNil(fontName) then
		fontName = BSYC.DEFAULT_FONT_NAME
		BSYC.options.extTT_Font = fontName
	end
	fontObject:SetFont(BSYC:GetFontPath(fontName), BSYC.options.extTT_FontSize, flags)
	BSYC.__font = fontObject

	if BSYC.GetModule then
		local extTip = BSYC:GetModule("ExtTip", true)
		if extTip and extTip.ApplyFont then
			pcall(extTip.ApplyFont, extTip)
		end
	end
end

--------------------

function BSYC:CanDoCurrency()
	--Classic servers do have some implementations of these features installed, so we have to do checks
	--WOTLK has only a partial implementation of the C_CurrencyInfo API, so we have to check for that as well
	if C_CurrencyInfo and C_CurrencyInfo.GetCurrencyListInfo then return true end
	if GetCurrencyListInfo then return true end
	if C_CurrencyInfo and C_CurrencyInfo.GetCurrencyListLink then return true end
	if GetCurrencyListLink then return true end
	return false
end

function BSYC:CanDoProfessions()
	if not GetProfessions or not GetProfessionInfo then return false end

	-- Retail (Dragonflight+): Uses C_TradeSkillUI
	if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
		if not C_TradeSkillUI.IsTradeSkillLinked or not C_TradeSkillUI.IsTradeSkillGuild or not C_TradeSkillUI.IsNPCCrafting then return false end
		if not C_TradeSkillUI.GetBaseProfessionInfo or not C_TradeSkillUI.GetChildProfessionInfo then return false end
		if not C_TradeSkillUI.GetCategories or not C_TradeSkillUI.GetCategoryInfo then return false end
		if not C_TradeSkillUI.GetRecipeInfo then return false end
		return true
	end

	-- Classic (Vanilla/TBC/Wrath): Uses GetTradeSkillInfo/GetCraftInfo
	if GetNumTradeSkills and GetTradeSkillInfo and GetTradeSkillRecipeLink then
		return true
	end

	return false
end

local BSYC_FRAME_MODULE_LIST = {
	"Blacklist",
	"Whitelist",
	"Currency",
	"Professions",
	"Recipes",
	"Gold",
	"Profiles",
	"Search",
	"SearchFilters",
	"SortOrder",
	"Debug",
	"Details",
}

function BSYC:ResetFramePositions()
	for i=1, #BSYC_FRAME_MODULE_LIST do
		local mName = BSYC_FRAME_MODULE_LIST[i]
		if BSYC:GetModule(mName, true) and BSYC:GetModule(mName).frame then
			BSYC:GetModule(mName).frame:ClearAllPoints()
			BSYC:GetModule(mName).frame:SetPoint("CENTER",UIParent,"CENTER", 0, 0)
		end
	end
end

function BSYC:GetBSYC_FrameLevel()
	local count = 0
	local moduleList = BSYC_FRAME_MODULE_LIST
	for i=1, #moduleList do
		local mName = moduleList[i]
		if BSYC:GetModule(mName, true) and BSYC:GetModule(mName).frame and BSYC:GetModule(mName).frame:IsVisible() then
			--20 is a nice healthy number to push the frame in levels, this compensates for frames within the frames that may have varying levels like scrollframes
			count = count + 20
		end
	end
	return count
end

function BSYC:SetBSYC_FrameLevel(module)
	if module and module.frame then
		local bsycLVL = self:GetBSYC_FrameLevel()
		--set the frame level higher than any visible ones to overlap it
		module.frame:SetFrameLevel(bsycLVL or 1)
		--check for the closeBtn otherwise it overlaps, because the Blizzard template sets the framelevel to 510 for UIPanelCloseButton
		if module.frame.closeBtn then
			module.frame.closeBtn:SetFrameLevel((bsycLVL or 1) + 1) --you have to increment it at least once to draw over our frame background
		end
	end
end

BSYC.timerFrame = CreateFrame("Frame")
BSYC.timerFrame:Hide()
BSYC.timers = BSYC.timers or {}
BSYC.timersByName = BSYC.timersByName or {}

local HAS_C_TIMER = (C_Timer and type(C_Timer.NewTimer) == "function")

local function FireTimer(tmr)
	Debug(BSYC_DL.SL3, "DoTimer", tmr.name, tmr.origDelay, tmr.object, tmr.func)

	if type(tmr.func) == "string" then
		local obj = tmr.object
		local method = obj and obj[tmr.func]
		if type(method) == "function" then
			method(obj, unpack(tmr.argsList or {}, 1, tmr.argsCount))
		end
	elseif type(tmr.func) == "function" then
		tmr.func(unpack(tmr.argsList or {}, 1, tmr.argsCount))
	end
end

function BSYC:StartTimer(name, delay, selfObj, func, ...)
	if not name then return end

	delay = tonumber(delay) or 0
	local argsCount = select("#", ...)
	local argsList = { ... }

	-- Enforce uniqueness by name; StartTimer is used as a debounce in many places.
	self:StopTimer(name)

	-- Prefer C_Timer when available (no OnUpdate scanning).
	if HAS_C_TIMER then
		local tmr = {
			func = func,
			object = selfObj,
			origDelay = delay,
			name = name,
			argsCount = argsCount,
			argsList = argsList,
		}

		self.timersByName[name] = tmr
		tmr.handle = C_Timer.NewTimer(delay, function()
			if self.timersByName[name] ~= tmr then return end -- replaced/cancelled
			self.timersByName[name] = nil
			FireTimer(tmr)
		end)

		return
	end

	-- Fallback: manual OnUpdate timers for older clients.
	table.insert(self.timers, {
		func = func,
		object = selfObj,
		delay = delay,
		origDelay = delay,
		name = name,
		argsCount = argsCount,
		argsList = argsList,
	})
	self.timerFrame:Show() --show frame to start the OnUpdate
end

function BSYC:StopTimer(name)
	if not name then return end

	-- C_Timer path
	local tmr = self.timersByName and self.timersByName[name]
	if tmr then
		self.timersByName[name] = nil
		if tmr.handle and type(tmr.handle.Cancel) == "function" then
			tmr.handle:Cancel()
		end
	end

	-- Fallback list removal (iterate backwards since we are using table.remove)
	for i = #self.timers, 1, -1 do
		if self.timers[i] and self.timers[i].name == name then
			table.remove(self.timers, i)
		end
	end

	if self.timerFrame and (not self.timers or #self.timers < 1) then
		self.timerFrame:Hide()
	end
end

BSYC.timerFrame:SetScript("OnUpdate", function(self, elapsed)
	local chk = false
	--iterate backwards since we are using table.remove
	for i=#BSYC.timers, 1, -1 do
		local tmr = BSYC.timers[i]
		if tmr then
			tmr.delay = tmr.delay - elapsed

			if tmr.delay < 0 then
				FireTimer(tmr)
				table.remove(BSYC.timers, i)
			end
			chk = true
		end
	end
    if not BSYC.timers or #BSYC.timers < 1 or not chk then
        BSYC.timerFrame:Hide()
    end
end)

--create base DB entries before we load any modules
function BSYC:OnEnable()

	--initiate database
	BagSyncDB = BagSyncDB or {}

	--load the options and blacklist
	BagSyncDB["options§"] = BagSyncDB["options§"] or {}
	BagSyncDB["blacklist§"] = BagSyncDB["blacklist§"] or {}
	BagSyncDB["whitelist§"] = BagSyncDB["whitelist§"] or {}
	BagSyncDB["savedsearch§"] = BagSyncDB["savedsearch§"] or {}
	BagSyncDB["forceDBReset§"] = BagSyncDB["forceDBReset§"] or forceDBReset

	--main DB table
	BSYC.db = BSYC.db or {}
	BSYC.db.blacklist = BagSyncDB["blacklist§"]
	BSYC.db.whitelist = BagSyncDB["whitelist§"]
	BSYC.db.savedsearch = BagSyncDB["savedsearch§"]

	--setup the debug values since Debug module loads before Data module
	BSYC.options = BagSyncDB["options§"]

	--check for resets
	--BSYC:CheckDB_Reset()

	BSYC:SetDefaults("debug", debugDefaults)
end
