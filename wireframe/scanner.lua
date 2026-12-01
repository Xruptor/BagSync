--[[
	scanner.lua
		Scanner module for BagSync, scans bags, bank, currency, etc...

		BagSync - All Rights Reserved - (c) 2025
		License included with addon.

--]]

local BSYC = select(2, ...) --grab the addon namespace
local Scanner = BSYC:NewModule("Scanner")
local Unit = BSYC:GetModule("Unit")
local Data = BSYC:GetModule("Data")
local Utility = BSYC:GetModule("Utility")
local L = BSYC.L

local _G = _G
local type, tonumber, tostring = type, tonumber, tostring
local pairs, ipairs = pairs, ipairs
local tinsert, tconcat = table.insert, table.concat
local strtrim = _G.strtrim
local strmatch = string.match
local time = _G.time
local CreateFrame = _G.CreateFrame
local UIParent = _G.UIParent
local Enum = _G.Enum
local C_Container = _G.C_Container
local C_TooltipInfo = _G.C_TooltipInfo
local C_PetJournal = _G.C_PetJournal
local C_TradeSkillUI = _G.C_TradeSkillUI
local C_AuctionHouse = _G.C_AuctionHouse
local C_Bank = _G.C_Bank
local C_Item = _G.C_Item
local ItemLocation = _G.ItemLocation
local GetInventoryItemLink = _G.GetInventoryItemLink
local GetInventoryItemCount = _G.GetInventoryItemCount
local GetInventorySlotInfo = _G.GetInventorySlotInfo
local GetVoidItemInfo = _G.GetVoidItemInfo
local GetNumGuildBankTabs = _G.GetNumGuildBankTabs
local GetGuildBankTabInfo = _G.GetGuildBankTabInfo
local GetGuildBankItemLink = _G.GetGuildBankItemLink
local GetGuildBankItemInfo = _G.GetGuildBankItemInfo
local GetGuildBankMoney = _G.GetGuildBankMoney
local CheckInbox = _G.CheckInbox
local GetInboxNumItems = _G.GetInboxNumItems
local GetInboxItem = _G.GetInboxItem
local GetInboxItemLink = _G.GetInboxItemLink
local GetInboxHeaderInfo = _G.GetInboxHeaderInfo
local GetSendMailCOD = _G.GetSendMailCOD
local GetSendMailItem = _G.GetSendMailItem
local GetSendMailItemLink = _G.GetSendMailItemLink
local GetNumAuctionItems = _G.GetNumAuctionItems
local GetAuctionItemInfo = _G.GetAuctionItemInfo
local GetAuctionItemLink = _G.GetAuctionItemLink
local GetAuctionItemTimeLeft = _G.GetAuctionItemTimeLeft
local GetPlayerInfoByGUID = _G.GetPlayerInfoByGUID
local GetProfessions = _G.GetProfessions
local GetProfessionInfo = _G.GetProfessionInfo
local GetNumCrafts = _G.GetNumCrafts
local GetCraftInfo = _G.GetCraftInfo
local GetCraftItemLink = _G.GetCraftItemLink
local GetCraftDisplaySkillLine = _G.GetCraftDisplaySkillLine
local IsReagentBankUnlocked = _G.IsReagentBankUnlocked
local HasKey = _G.HasKey
local CanUseVoidStorage = _G.CanUseVoidStorage
local ATTACHMENTS_MAX_RECEIVE = _G.ATTACHMENTS_MAX_RECEIVE
local ATTACHMENTS_MAX_SEND = _G.ATTACHMENTS_MAX_SEND

local BagIndex = Enum and Enum.BagIndex
local BankType = Enum and Enum.BankType

--https://github.com/tomrus88/BlizzardInterfaceCode/blob/master/Interface/AddOns/Blizzard_VoidStorageUI/Blizzard_VoidStorageUI.lua
local VOID_STORAGE_MAX = 80
local VOID_STORAGE_PAGES = 2

local MAX_GUILDBANK_SLOTS_PER_TAB = 98

local FirstEquipped = _G.INVSLOT_FIRST_EQUIPPED
local LastEquipped = _G.INVSLOT_LAST_EQUIPPED

local CURRENCY_QUESTION_ICON = 134400
local AUCTION_TIMELEFT_SECONDS = { 30*60, 2*60*60, 12*60*60, 48*60*60 } -- reuse to avoid per-scan alloc
--mail sits in a mailbox for 30 days, or 3 days when it's cash on delivery
local MAIL_DAYS, MAIL_COD_DAYS = 30, 3

--backup scanner in case C_TooltipInfo doesn't exist
local scannerTooltip = CreateFrame("GameTooltip", "BagSyncScannerTooltip", UIParent, "GameTooltipTemplate")

Scanner.currencyTransferInProgress = false
Scanner.lastCurrencyID = 0
Scanner.pendingMail = { items = {} }

local function Debug(level, ...)
	if BSYC.DEBUG then BSYC.DEBUG(level, "Scanner", ...) end
end

local isSafeTable = Utility and Utility.IsSafeTable and function(v)
	return Utility:IsSafeTable(v)
end or function(v)
	-- Safe type check to avoid crashing on secret values (Retail 12.0+)
	local ok, result = pcall(_G.type, v)
	if ok then return result == "table" end
	return false
end


local function PickCurrencyIcon(icon1, icon2)
	--icon1 is extraCurrencyType on older APIs, but some clients pass iconFileID here.
	if icon1 and tonumber(icon1) and tonumber(icon1) > 5 then
		return icon1
	end
	if icon2 and tonumber(icon2) and tonumber(icon2) > 5 then
		return icon2
	end
	return CURRENCY_QUESTION_ICON
end

local function UnpackCurrencyInfo(infoOrName, isHeaderFlag, isHeaderExpandedFlag, count, extraCurrencyType, iconFileID)
	if type(infoOrName) == "table" then
		-- Currency info tables from C_CurrencyInfo.GetCurrencyListInfo are safe to read
		-- (name, isHeader, quantity, iconFileID are public API properties)
		return infoOrName.name, infoOrName.isHeader, infoOrName.isHeaderExpanded, infoOrName.quantity or 0, infoOrName.iconFileID or CURRENCY_QUESTION_ICON
	end
	return infoOrName, isHeaderFlag, isHeaderExpandedFlag, count or 0, PickCurrencyIcon(extraCurrencyType, iconFileID)
end

--run once we are not queued by a queue check
function Scanner:_ResetTooltipsNow()
	self._tooltipResetQueued = nil
	--the true is to set it to silent and not return an error if not found
	local tooltipModule = BSYC:GetModule("Tooltip", true)
	if tooltipModule then tooltipModule:ResetLastLink() end
end

--true if two saved item lists hold the same items in the same order
local function SameItems(oldItems, newItems)
	if oldItems == newItems then return true end
	if not oldItems or not newItems or #oldItems ~= #newItems then return false end
	for i = 1, #newItems do
		if oldItems[i] ~= newItems[i] then return false end
	end
	return true
end

--lets add a spam check for this because multiple scanners can be requesting it at same time.
function Scanner:ResetTooltips()
	if self._tooltipResetQueued then return end
	self._tooltipResetQueued = true
	BSYC:StartTimer("BAGSYNC_SCANNER_RESET_TOOLTIPS", 0, Scanner, "_ResetTooltipsNow")
end

--https://warcraft.wiki.gg/wiki/BagID
--https://warcraft.wiki.gg/wiki/Enum.BagIndex
function Scanner:GetBagSlots(bagType)
	if bagType == "bag" then
		return BagIndex.Backpack, BagIndex.Bag_4

	elseif bagType == "bank" then
		if BSYC.IsBankTabsActive then
			--Retail: CharacterBankTab_1..6, WoW Forever: CharacterBankTab_1..9 (see BSYC.BankTabIndex in core.lua)
			local tabIndex = BSYC.BankTabIndex
			return (tabIndex and tabIndex.first) or BagIndex.CharacterBankTab_1, (tabIndex and tabIndex.last) or BagIndex.CharacterBankTab_6
		else
			--classic server bank bags start at 5 so these are off by one, the actual bank slot 5 is the reagentbank variable, so we have to use that
			--that's because the classic bank slots are wrong, so all of them need to be subtracted by 1.
			--https://us.forums.blizzard.com/en/wow/t/bug-enumbagslotflags-keys-different-to-retail/1912948
			--Special thanks to Schlapstick on anniversary server for helping me out with this. :)
			local firstBankSlot = (not BSYC.IsReagentBagActive and BagIndex.ReagentBag) or BagIndex.BankBag_1
			return firstBankSlot, BagIndex.BankBag_7
		end
	end
end

function Scanner:IsBackpack(bagid)
	if not bagid then return false end
	return bagid == BagIndex.Backpack
end

function Scanner:IsBackpackBag(bagid)
	if not bagid then return false end
	local minCnt, maxCnt = self:GetBagSlots("bag")
	return bagid >= minCnt and bagid <= maxCnt
end

function Scanner:IsKeyring(bagid)
	if not bagid then return false end
	if bagid == BagIndex.Keyring and (not HasKey or not HasKey()) then
		return false
	end
	return bagid == BagIndex.Keyring
end

function Scanner:IsBank(bagid)
	if not bagid then return false end
	return bagid == BagIndex.Bank
end

function Scanner:IsBankBag(bagid)
	if not bagid then return false end
	local minCnt, maxCnt = self:GetBagSlots("bank")
	return bagid >= minCnt and bagid <= maxCnt
end

function Scanner:IsReagentBag(bagid)
	if not bagid then return false end
	--don't process if it's not enabled or we are at the bank (since on classic the reagentbag num 5 is the first bank bag slot)
	if not BSYC.IsReagentBagActive then return false end
	return bagid == BagIndex.ReagentBag
end

function Scanner:IsWarbandBank(bagid)
	if not bagid then return false end
	if not BSYC.isWarbandActive then return false end
	return BSYC.WarbandIndex.bags[bagid]
end

function Scanner:StartupScans()
	Debug(BSYC_DL.INFO, "StartupScans", BSYC.startupScanChk)
	if BSYC.startupScanChk then return end --only do this once per load.  Does not include /reloadui

	self:SaveEquipment()

	local minCnt, maxCnt = self:GetBagSlots("bag")
	for i = minCnt, maxCnt do
		self:SaveBag("bag", i)
	end

	--save reagent bag if active
	if BSYC.IsReagentBagActive then
		self:SaveBag("bag", BagIndex.ReagentBag)
	end

	--check keyring, Enum.BagIndex.Keyring is nil on servers that have it disabled
	if BagIndex.Keyring and HasKey and HasKey() then
		self:SaveBag("bag", BagIndex.Keyring)
	else
		--cleanup old keyring stuff if it's disabled
		local xKeyRing = BagIndex.Keyring or -1
		if xKeyRing and BSYC.db.player.bag and BSYC.db.player.bag[xKeyRing] then
			BSYC.db.player.bag[xKeyRing] = nil
		end
	end

	--save currency, if the list isn't loaded yet the saved currencies are kept and the scan is tried again
	-- Delay by 3 seconds to allow login events (UNIT_INVENTORY_CHANGED, BAG_UPDATE) to settle
	-- This prevents race conditions where rapid bag updates interrupt currency scanning
	Debug(BSYC_DL.FINE, "StartupScans - Queueing SaveCurrency with 3-second delay to allow login events to settle")
	BSYC:StartTimer("StartupCurrency", 3, Scanner, "SaveCurrency", true)
	-- Note: CURRENCY_DISPLAY_UPDATE will handle any additional currency updates if needed

	--cleanup the auction DB and any expired mail
	Data:CheckExpiredAuctions()
	Data:CheckExpiredMail()

	--cleanup any unlearned tradeskills
	self:CleanupProfessions()

	--populate the cache
	Data:PopulateItemCache("background")

	BSYC.startupScanChk = true
end

function Scanner:SaveBag(bagtype, bagid)
	Debug(BSYC_DL.INFO, "SaveBag", bagtype, bagid, BSYC.tracking.bag)
	if not bagtype or not bagid then return end
	if not BSYC.tracking[bagtype] then return end
	if not BSYC.db.player then return end

	local bagDB = BSYC.db.player[bagtype]
	if not bagDB then
		bagDB = {}
		BSYC.db.player[bagtype] = bagDB
	end

	local api = BSYC.API
	local getNumSlots = api and api.GetContainerNumSlots
	local getContainerLinkCount = api and api.GetContainerItemLinkCount
	if not getNumSlots or not getContainerLinkCount then
		-- API missing on this client; skip scan to avoid errors.
		bagDB[bagid] = nil
		return
	end

	local slotItems
	local numSlots = getNumSlots(bagid)
	if numSlots and numSlots > 0 then
		slotItems = {}

		for slot = 1, numSlots do
			local link, count = getContainerLinkCount(bagid, slot)
			if link then
				local tmpItem = BSYC:ParseItemLink(link, count)
				Debug(BSYC_DL.FINE, "SaveBag", bagtype, bagid, tmpItem)
				slotItems[#slotItems + 1] = tmpItem
			end
		end
	end

	--the catch-all rescans (quests, inventory changes) mostly find nothing new, so leave the saved bag and tooltips alone then
	if SameItems(bagDB[bagid], slotItems) then return end

	bagDB[bagid] = slotItems
	self:ResetTooltips()
end

function Scanner:SaveEquippedBags(bagtype)
	Debug(BSYC_DL.INFO, "SaveEquippedBags", bagtype, BSYC.options.showEquipBagSlots, BSYC.IsBankTabsActive)
	if not bagtype then return end
	if not BSYC.db.player then return end

	--don't save bank bags if tabs is enabled, because they are using bank tabs instead
	if bagtype == "bank" and BSYC.IsBankTabsActive then
		if BSYC.IsBankBagSlotsActive and C_Bank.ShouldUsePlayerBagsInBank() then
			return self:SaveBankTabBags()
		end
		if BSYC.db.player.equipbags and BSYC.db.player.equipbags.bank then BSYC.db.player.equipbags.bank = nil end
		return
	end
	if not BSYC.db.player.equipbags then BSYC.db.player.equipbags = {} end
	if not BSYC.db.player.equipbags.bag then BSYC.db.player.equipbags.bag = {} end
	if not BSYC.IsBankTabsActive and not BSYC.db.player.equipbags.bank then BSYC.db.player.equipbags.bank = {} end

	local containerToInventoryID = C_Container and C_Container.ContainerIDToInventoryID
	if not containerToInventoryID then return end

	local slotItems = {}

	-- add the bag slots (EQUIPPED bags only; do NOT include Backpack/container 0)
	local minCnt, maxCnt

	if bagtype == "bag" then
		-- equipped bag containers are 1..4 (plus the reagent bag); backpack (0) is NOT an equipped bag slot
		minCnt, maxCnt = BagIndex.Bag_1, BagIndex.Bag_4
		if BSYC.IsReagentBagActive then maxCnt = BagIndex.ReagentBag end
	else
		-- bank equip bags stay based on GetBagSlots()
		minCnt, maxCnt = self:GetBagSlots(bagtype)
	end

	-- sanity range for equipped bag inventory slots (Bag0Slot..Bag3Slot)
	local bagInvMin, bagInvMax, reagentInvID
	if bagtype == "bag" and GetInventorySlotInfo then
		bagInvMin = GetInventorySlotInfo("Bag0Slot")
		bagInvMax = GetInventorySlotInfo("Bag3Slot")
		if BSYC.IsReagentBagActive then
			local ok, slotID = pcall(GetInventorySlotInfo, "ReagentBag0Slot")
			reagentInvID = ok and slotID or nil
		end
	end

	for i = minCnt, maxCnt do
		local invID = containerToInventoryID(i)

		-- OPTIONAL HARDENING: ensure this invID is actually a bag slot
		if bagtype == "bag" then
			if not (invID and ((bagInvMin and bagInvMax and invID >= bagInvMin and invID <= bagInvMax) or invID == reagentInvID)) then
				invID = nil
			end
		end

		if invID then
			local bagLink = GetInventoryItemLink("player", invID)
			if bagLink then
				local parseLink = BSYC:ParseItemLink(bagLink)
				if parseLink then
					local encodeStr = BSYC:EncodeOpts({bagslot=i}, parseLink)
					if encodeStr then
						slotItems[#slotItems + 1] = encodeStr
					end
				end
			end
		end
	end

	BSYC.db.player.equipbags[bagtype] = slotItems
	self:ResetTooltips()
end

--WoW Forever uses actual bags for the bank tabs.  The first tab is the bank itself, so the bags start at slot 2.
function Scanner:SaveBankTabBags()
	if not C_Item or not C_Item.DoesItemExist or not C_Item.GetItemLink or not ItemLocation then return end

	local ok, tabData = pcall(C_Bank.FetchPurchasedBankTabData, BankType.Character)
	--keep what we have if the tabs haven't loaded yet
	if not ok or type(tabData) ~= "table" or #tabData == 0 then return end

	local firstTab = (BSYC.BankTabIndex and BSYC.BankTabIndex.first) or BagIndex.CharacterBankTab_1
	local slotItems = {}

	for slot = 2, #tabData do
		local location = ItemLocation:CreateFromBagAndSlot(BagIndex.Characterbanktab, slot)
		if C_Item.DoesItemExist(location) then
			local parseLink = BSYC:ParseItemLink(C_Item.GetItemLink(location))
			if parseLink then
				--save the bag under its bank tab container, the same as the bank tab items
				local encodeStr = BSYC:EncodeOpts({bagslot=firstTab + slot - 1}, parseLink)
				if encodeStr then
					slotItems[#slotItems + 1] = encodeStr
				end
			end
		end
	end

	if not BSYC.db.player.equipbags then BSYC.db.player.equipbags = {} end
	BSYC.db.player.equipbags.bank = slotItems
	self:ResetTooltips()
end

function Scanner:SaveEquipment()
	Debug(BSYC_DL.INFO, "SaveEquipment", BSYC.tracking.equip)
	if not BSYC.tracking.equip then return end
	if not BSYC.db.player then return end
	if not BSYC.db.player.equip then BSYC.db.player.equip = {} end

	local slotItems = {}

	for slot = FirstEquipped, LastEquipped do
		local link = GetInventoryItemLink("player", slot)
		if link then
			local count = GetInventoryItemCount("player", slot)
			local tmpItem =  BSYC:ParseItemLink(link, count)
			Debug(BSYC_DL.FINE, "SaveEquipment", tmpItem, slot)
			slotItems[#slotItems + 1] = tmpItem
		end
	end

	self:SaveEquippedBags("bag")

	--check for ProfessionsFrame Inventory Slots
	if C_TradeSkillUI and C_TradeSkillUI.GetProfessionInventorySlots then

		--https://github.com/tomrus88/BlizzardInterfaceCode/blob/fe4bab5c1ffc87ae2919478efc59d03b76ef6b19/Interface/AddOns/Blizzard_Tutorials/Blizzard_Tutorials_Professions.lua
		local profInvSlots = C_TradeSkillUI.GetProfessionInventorySlots()

		if isSafeTable(profInvSlots) then
			for index = 1, #profInvSlots do
				local slotNumber = profInvSlots[index] + 1
				local link = GetInventoryItemLink("player", slotNumber)
				if link then
					local count = GetInventoryItemCount("player", slotNumber)
					local tmpItem =  BSYC:ParseItemLink(link, count)
					Debug(BSYC_DL.FINE, "SaveEquipment", "ProfessionSlot", tmpItem, slotNumber)
					slotItems[#slotItems + 1] = tmpItem
				end
			end
		end
	end

	BSYC.db.player.equip = slotItems
	self:ResetTooltips()
end

function Scanner:SaveBank(rootOnly)
	Debug(BSYC_DL.INFO, "SaveBank", rootOnly, Unit.atBank, BSYC.tracking.bank, BSYC.IsBankTabsActive)
	if not Unit.atBank or not BSYC.tracking.bank then return end

	--a warband (account) banker opens the bank window too, but the character bank can't be viewed there
	if BSYC.IsBankTabsActive and C_Bank and C_Bank.CanViewBank and Enum.BankType then
		local ok, canView = pcall(C_Bank.CanViewBank, Enum.BankType.Character)
		if ok and canView == false then
			Debug(BSYC_DL.INFO, "SaveBank", "CannotViewCharacterBank")
			return
		end
	end

	--save bank bags
	self:SaveEquippedBags("bank")

	if rootOnly then
		--force scan of bank bag -1, since blizzard never sends updates for it
		if BagIndex.Bank then
			self:SaveBag("bank", BagIndex.Bank)
		end
		self:ResetTooltips()
		return
	end

	local minCnt, maxCnt = self:GetBagSlots("bank")

	--bank tabs load after the bank opens, if none of them have slots yet keep what we already have instead of wiping it
	if BSYC.IsBankTabsActive and minCnt and maxCnt then
		local getNumSlots = BSYC.API.GetContainerNumSlots
		local hasSlots = false
		for i = minCnt, maxCnt do
			local numSlots = getNumSlots(i)
			if numSlots and numSlots > 0 then
				hasSlots = true
				break
			end
		end
		if not hasSlots then
			Debug(BSYC_DL.INFO, "SaveBank", "TabsNotReady")
			return
		end
	end

	--lets refresh the bank database, especially if the bagids got changed or we are using bank tabs now
	if BSYC.db.player.bank then BSYC.db.player.bank = {} end

	--force scan of bank bag -1, since blizzard never sends updates for it
	if BagIndex.Bank then
		self:SaveBag("bank", BagIndex.Bank)
	end

	if minCnt and maxCnt then
		for i = minCnt, maxCnt do
			self:SaveBag("bank", i)
		end
	end
	--scan the reagents as part of the bank scan, but make sure it's even enabled on server
	if IsReagentBankUnlocked then self:SaveReagents() end

	self:ResetTooltips()
end

function Scanner:SaveReagents()
	Debug(BSYC_DL.INFO, "SaveReagents", Unit.atBank, BSYC.tracking.reagents)
	if not Unit.atBank or not BSYC.tracking.reagents then return end

	if IsReagentBankUnlocked and IsReagentBankUnlocked() then
		self:SaveBag("reagents", BagIndex.Reagentbank)
	end
	self:ResetTooltips()
end

function Scanner:SaveVoidBank()
	Debug(BSYC_DL.INFO, "SaveVoidBank", Unit.atVoidBank, BSYC.tracking.void)
	if not Unit.atVoidBank or not BSYC.tracking.void then return end

	if not CanUseVoidStorage or not GetVoidItemInfo then
		-- API missing; clear stored data to avoid stale output.
		if BSYC.db.player.void then BSYC.db.player.void = nil end
		return
	end
	if not CanUseVoidStorage() then return end

	if not BSYC.db.player.void then BSYC.db.player.void = {} end

	local slotItems = {}

	for tab = 1, VOID_STORAGE_PAGES do
		for i = 1, VOID_STORAGE_MAX do
			local link = GetVoidItemInfo(tab, i)
			if link then
				slotItems[#slotItems + 1] = BSYC:ParseItemLink(link)
			end
		end
	end

	BSYC.db.player.void = slotItems
	self:ResetTooltips()
end

local petCacheByName = {}
local petCacheByIcon = {}
local petCachePetCount = 0

local function HideBattlePetTooltips()
	local battlePetTooltip = _G.BattlePetTooltip
	if battlePetTooltip then battlePetTooltip:Hide() end
	local floatingBattlePetTooltip = _G.FloatingBattlePetTooltip
	if floatingBattlePetTooltip then floatingBattlePetTooltip:Hide() end
end

-- fetch battle pet info from the tooltip APIs
local function FetchTooltipBattlePet(typeSlot, arg1, arg2)
	if typeSlot == "guild" then
		--MOP Classic and a few other classic servers don't have C_TooltipInfo implemented for some stupid reason. So check for that.  *facepalm*
		if C_TooltipInfo and C_TooltipInfo.GetGuildBankItem then
			local data = C_TooltipInfo.GetGuildBankItem(arg1, arg2)
			if isSafeTable(data) then
				return data.battlePetSpeciesID, data.battlePetLevel, data.battlePetBreedQuality,
					data.battlePetMaxHealth, data.battlePetPower, data.battlePetSpeed, data.battlePetName, data.id
			end
			return
		end

		local speciesID, level, breedQuality, maxHealth, power, speed, name = scannerTooltip:SetGuildBankItem(arg1, arg2)
		scannerTooltip:Hide()
		if speciesID and speciesID > 0 then
			return speciesID, level, breedQuality, maxHealth, power, speed, name
		end
		return
	end

	-- mail
	if C_TooltipInfo and C_TooltipInfo.GetInboxItem then
		local data = C_TooltipInfo.GetInboxItem(arg1, arg2)
		if isSafeTable(data) then
			return data.battlePetSpeciesID, data.battlePetLevel, data.battlePetBreedQuality,
				data.battlePetMaxHealth, data.battlePetPower, data.battlePetSpeed, data.battlePetName, data.id
		end
		return
	end

	--SetInboxItem can be a protected function, use pcall before attempting to use the scanner tooltip
	local ok, speciesID, level, breedQuality, maxHealth, power, speed, name = pcall(function()
		local _, s, l, q, h, p, sp, n = scannerTooltip:SetInboxItem(arg1, arg2)
		scannerTooltip:Hide()
		return s, l, q, h, p, sp, n
	end)
	if not ok then
		--SetInboxItem may be restricted; skip silently to avoid taint
		scannerTooltip:Hide()
		return
	end
	if speciesID and speciesID > 0 then
		return speciesID, level, breedQuality, maxHealth, power, speed, name
	end
end

local function findBattlePet(iconTexture, petName, typeSlot, arg1, arg2)
	Debug(BSYC_DL.INFO, "findBattlePet", iconTexture, petName, typeSlot, arg1, arg2, C_TooltipInfo and 'C_TooltipInfo', C_PetJournal and 'C_PetJournal')

	local speciesID, level, breedQuality, maxHealth, power, speed, name, dataID

	if BSYC.options.enableAccurateBattlePets and arg1 then
		--https://github.com/tomrus88/BlizzardInterfaceCode/blob/4e7b4f5df63d240038912624218ebb9c0c8a3edf/Interface/SharedXML/Tooltip/TooltipDataRules.lua
		--it may be possible to use C_PetJournal.GetPetStats(petID) in the future if the guildbank and mailbox return the GUID of the pet
		speciesID, level, breedQuality, maxHealth, power, speed, name, dataID = FetchTooltipBattlePet(typeSlot, arg1, arg2)

		--fixes a slight issue where occasionally due to server delay, the BattlePet tooltips are still shown on the screen and overlaps the GameTooltip
		HideBattlePetTooltips()

		if speciesID then
			return speciesID, level, breedQuality, maxHealth, power, speed, name
		end
	end

	if petName and C_PetJournal then
		local cachedSpeciesId = petCacheByName[petName]
		if cachedSpeciesId then
			return cachedSpeciesId
		end
		local speciesId = C_PetJournal.FindPetIDByName(petName)
		if speciesId then
			petCacheByName[petName] = speciesId
			return speciesId
		end
	end

	--this can be totally inaccurate, but until Blizzard allows us to get more info from the GuildBank in regards to Battle Pets.  This is the fastest way without scanning in tooltips.
	--Example:  Toxic Wasteling shares the same icon as Jade Oozeling
	if iconTexture and C_PetJournal and dataID ~= 82800 then
		local cachedSpeciesId = petCacheByIcon[iconTexture]
		if cachedSpeciesId then
			return cachedSpeciesId
		end

		local numPetsFn = C_PetJournal.GetNumPets
		local numPets = numPetsFn and numPetsFn() or 0
		if numPets ~= petCachePetCount then
			petCachePetCount = numPets
			for k in pairs(petCacheByIcon) do
				petCacheByIcon[k] = nil
			end
		end

		if numPets > 0 and C_PetJournal.GetPetInfoByIndex then
			for index = 1, numPets do
				local _, petSpeciesID, _, _, _, _, _, _, icon = C_PetJournal.GetPetInfoByIndex(index)
				if icon == iconTexture then
					petCacheByIcon[iconTexture] = petSpeciesID
					return petSpeciesID
				end
			end
		end
	end
end

function Scanner:SaveGuildBank(tabID)
	if not BSYC.tracking.guild then return end
	if Scanner.isScanningGuild then return end

	local guildDB = Data:CheckGuildDB()
	if not guildDB then
		--we don't have a guild object to work with
		Scanner.isScanningGuild = false
		self:ResetTooltips()
		return
	end

	Scanner.isScanningGuild = true
	if not guildDB.tabs then guildDB.tabs = {} end

	local tabMin, tabMax = 1, GetNumGuildBankTabs()
	if not tabMax or tabMax < 1 then
		Scanner.isScanningGuild = false
		self:ResetTooltips()
		return
	end
	if tabID then
		--if we have tabID we are only scanning a specific tab
		tabMin, tabMax = tabID, tabID
	end
	Debug(BSYC_DL.INFO, "SaveGuildBank", "FoundGuild", Unit.atGuildBank, tabMin, tabMax)

	for tab=tabMin, tabMax do
		local slotItems = {}
		local _, _, isViewable = GetGuildBankTabInfo(tab)

		--if we don't check for isViewable we get a weirdo permissions error for the player when they attempt it
		if isViewable then
			for slot = 1, MAX_GUILDBANK_SLOTS_PER_TAB do
				local link = GetGuildBankItemLink(tab, slot)

				if link then
					local shortID = BSYC:GetShortItemID(link)
					local iconTexture, count = GetGuildBankItemInfo(tab, slot)

					--check if it's a battle pet cage or something, pet cage is 82800.  This is the placeholder for battle pets
					--if it's a battlepet link it will be parsed anyways in ParseItemLink
					if shortID and tonumber(shortID) == 82800 then
						link = BSYC:CreateFakeID(nil, nil, findBattlePet(iconTexture, nil, "guild", tab, slot))
					else
						link = BSYC:ParseItemLink(link, count)
					end

					if link then
						Debug(BSYC_DL.FINE, "SaveGuildBank", tab, slot, iconTexture, link)
						slotItems[#slotItems + 1] = link
					end
				end
			end
			guildDB.tabs[tab] = slotItems
		end
	end

	--a full scan also clears out tabs the guild doesn't have anymore
	if not tabID then
		for tab in pairs(guildDB.tabs) do
			if type(tab) ~= "number" or tab > tabMax then
				guildDB.tabs[tab] = nil
			end
		end
	end

	local player = Unit:GetPlayerInfo()
	guildDB.money = GetGuildBankMoney()
	guildDB.faction = player.faction
	guildDB.realmKey = player.realmKey
	guildDB.rwsKey = player.rwsKey

	Scanner.isScanningGuild = false
	self:ResetTooltips()
end

function Scanner:SaveGuildBankMoney()
	if not BSYC.tracking.guild then return end
	if not Unit.atGuildBank then return end
	if Scanner.isScanningGuild then return end

	local guildDB = Data:CheckGuildDB()
	if not guildDB then
		self:ResetTooltips()
		return
	end
	Debug(BSYC_DL.INFO, "SaveGuildBankMoney", GetGuildBankMoney())
	guildDB.money = GetGuildBankMoney()
	self:ResetTooltips()
end

local function ParseWarbandSlot(getContainerLinkCount, bagID, slotID)
	if not bagID or not slotID then return end
	local link, count = getContainerLinkCount(bagID, slotID)
	if link then
		local tmpItem = BSYC:ParseItemLink(link, count)
		Debug(BSYC_DL.FINE, "ParseWarbandSlot", bagID, slotID, tmpItem)
		return tmpItem
	end
end

--closedBank is used for a single tab that changed while the bank was closed (crafting with warband reagents)
function Scanner:SaveWarbandBank(bagID, closedBank)
	Debug(BSYC_DL.INFO, "SaveWarbandBank", BSYC.tracking.warband, bagID, closedBank)
	if not BSYC.isWarbandActive then return end
	if not BSYC.tracking.warband then return end
	if not Unit.atWarbandBank and not Unit.atBank and not (closedBank and bagID) then return end

	if not C_Bank or not C_Bank.FetchPurchasedBankTabData then return end
	if not BankType or not BankType.Account then return end
	local warbandDB = Data:CheckWarbandBankDB()
	if not warbandDB then return end

	local allTabs = C_Bank.FetchPurchasedBankTabData(BankType.Account)
	if not allTabs then return end

	local api = BSYC.API
	local getNumSlots = api and api.GetContainerNumSlots
	local getContainerLinkCount = api and api.GetContainerItemLinkCount
	if not getNumSlots or not getContainerLinkCount then
		-- API missing on this client; skip scan to avoid errors.
		return
	end

	if not bagID then
		--scan everything
		for tabID, tabData in ipairs(allTabs) do
			local slotItems = {}
			if not warbandDB.tabs then warbandDB.tabs = {} end

			local tabBagID = tabData.ID or BSYC.WarbandIndex.tabs[tabID]
			local numSlots = tabBagID and getNumSlots(tabBagID) or 0
			Debug(BSYC_DL.INFO, "SaveWarbandBank", tabID, tabBagID, numSlots)

			--a purchased tab always has slots, zero means it hasn't loaded yet so keep what we have
			if numSlots > 0 then
				for slotID = 1, numSlots do
					local link = ParseWarbandSlot(getContainerLinkCount, tabBagID, slotID)
					if link then
						slotItems[#slotItems + 1] = link
					end
				end
				warbandDB.tabs[tabID] = slotItems
			end
		end
	else
		--scan specific bag/tab
		local slotItems = {}
		local tabID = BSYC.WarbandIndex.bags[bagID]

		local numSlots = tabID and getNumSlots(bagID) or 0
		if numSlots > 0 then
			if not warbandDB.tabs then warbandDB.tabs = {} end
			Debug(BSYC_DL.INFO, "SaveWarbandBank", tabID, bagID, numSlots)

			for slotID = 1, numSlots do
				local link = ParseWarbandSlot(getContainerLinkCount, bagID, slotID)
				if link then
					slotItems[#slotItems + 1] = link
				end
			end

			warbandDB.tabs[tabID] = slotItems
		end
	end

	self:ResetTooltips()
end

function Scanner:SaveWarbandBankMoney()
	if not BSYC.isWarbandActive then return end
	if not BSYC.tracking.warband then return end
	if not Unit.atWarbandBank and not Unit.atBank then return end
	if not C_Bank or not C_Bank.FetchDepositedMoney then return end
	if not BankType or not BankType.Account then return end

	local warbandDB = Data:CheckWarbandBankDB()
	if not warbandDB then return end
	local money = C_Bank.FetchDepositedMoney(BankType.Account)

	Debug(BSYC_DL.INFO, "SaveWarbandBankMoney", money)
	warbandDB.money = money
	self:ResetTooltips()
end

function Scanner:SaveMailbox(isShow)
	Debug(BSYC_DL.INFO, "SaveMailbox", isShow, Unit.atMailbox, BSYC.tracking.mailbox, self.isCheckingMail)
	if not Unit.atMailbox or not BSYC.tracking.mailbox then return end
	if not BSYC.db.player.mailbox then BSYC.db.player.mailbox = {} end

	if self.isCheckingMail then return end --prevent overflow from CheckInbox()
	self.isCheckingMail = true

	--used to initiate mail check from server, for some reason GetInboxNumItems() returns zero sometimes
	--even though the user has mail in the mailbox.  This can be attributed to lag.
	if isShow then
		--only do this once it causes a continously mail spam loop in Classic and we can avoid spam as well in Retail
		CheckInbox()
	end

	local slotItems = {}
	local numInbox = GetInboxNumItems()

	--scan the inbox
	if (numInbox > 0) then
		local now = time()
		for mailIndex = 1, numInbox do
			--save when the mail expires, so it can be removed from the mailbox even if the character never checks it again
			local daysLeft = GetInboxHeaderInfo and select(7, GetInboxHeaderInfo(mailIndex))
			local mailExp = tonumber(daysLeft) and (now + math.floor(daysLeft * 86400))

			for i = 1, ATTACHMENTS_MAX_RECEIVE do
				local name, itemID, itemTexture, count = GetInboxItem(mailIndex, i)
				local link = GetInboxItemLink(mailIndex, i)

				if name and link then

					--check for battle pet cages
					if itemID and itemID == 82800 then
						link = BSYC:CreateFakeID(nil, nil, findBattlePet(itemTexture, name, "mail", mailIndex, i))
					else
						link = BSYC:ParseItemLink(link, count)
					end

					if link and mailExp then
						link = BSYC:EncodeOpts({mailexp=mailExp}, link) or link
					end

					if link then
						Debug(BSYC_DL.FINE, "SaveMailbox", mailIndex, i, link)
						slotItems[#slotItems + 1] = link
					end
				end
			end
		end
	end

	BSYC.db.player.mailbox = slotItems

	self.isCheckingMail = false
	self:ResetTooltips()
end

local function FindUnitByName(realmDB, lowerName)
	for unitKey, unitData in pairs(realmDB) do
		if type(unitData) == "table" and not BSYC.hasMark(unitKey, "©") and unitKey:lower() == lowerName then
			return unitData, unitKey
		end
	end
end

--mail recipients are typed in by hand, so match the name regardless of case and resolve a realm given as Name-Realm
local function FindMailRecipient(mailTo)
	mailTo = strtrim and strtrim(mailTo) or mailTo

	--WoW Forever names are unique across the region, so the recipient has no realm and can be on any of our realms
	if Unit:IsRegionalNames() then
		local lowerName = mailTo:gsub("%-.*$", ""):lower()
		local playerRealm = Unit:GetPlayerRealm()
		local realmDB = BagSyncDB[playerRealm]
		local unitData, unitKey
		if realmDB then
			unitData, unitKey = FindUnitByName(realmDB, lowerName)
		end
		if unitData then
			return unitData, unitKey, playerRealm
		end
		for realmKey, otherDB in pairs(BagSyncDB) do
			if type(otherDB) == "table" and not BSYC.hasMark(realmKey, "§") and otherDB ~= realmDB then
				unitData, unitKey = FindUnitByName(otherDB, lowerName)
				if unitData then
					return unitData, unitKey, realmKey
				end
			end
		end
		return
	end

	local mailRealm = Unit:GetPlayerRealm()
	local target, realm = strmatch(mailTo, "^(.-)%-(.+)$")
	if target and target ~= "" then
		mailTo, mailRealm = target, Unit:GetTrueRealmName(realm)
	end

	local realmDB = BagSyncDB[mailRealm]
	if not realmDB then return end
	if realmDB[mailTo] then
		return realmDB[mailTo], mailTo, mailRealm
	end

	local unitData, unitKey = FindUnitByName(realmDB, mailTo:lower())
	if unitData then
		return unitData, unitKey, mailRealm
	end
end

function Scanner:SendMail(mailTo, addMail)
	Debug(BSYC_DL.INFO, "SendMail", mailTo, addMail)
	if not BSYC.tracking.mailbox then return end
	if not Unit.atMailbox then return end

	if not addMail then
		if not mailTo then return end

		Scanner.pendingMail = Scanner.pendingMail or {items={}}
		Scanner.pendingMail.mailTo = mailTo
		local isCOD = GetSendMailCOD and (tonumber(GetSendMailCOD()) or 0) > 0
		Scanner.pendingMail.expires = time() + ((isCOD and MAIL_COD_DAYS or MAIL_DAYS) * 86400)
		local pendingItems = Scanner.pendingMail.items
		for i = #pendingItems, 1, -1 do
			pendingItems[i] = nil
		end

		for i=1, ATTACHMENTS_MAX_SEND do
			local name, itemID, texture, count, quality = GetSendMailItem(i)
			if itemID then
				--we don't have to worry about BattlePets as the actual itemLink is returned instead of the PetCage
				local sendLink = GetSendMailItemLink(i)
				local link = BSYC:ParseItemLink(sendLink, count)
				Debug(BSYC_DL.FINE, "SendMail-Queue", mailTo, name, itemID, count, quality, link)

				local slotItems = {}
				slotItems.name = name
				slotItems.link = link
				slotItems.itemID = itemID
				slotItems.texture = texture
				slotItems.count = count
				slotItems.quality = quality
				slotItems.sendLink = sendLink

				tinsert(pendingItems, slotItems)
			end
		end
	else
		if not Scanner.pendingMail or not Scanner.pendingMail.mailTo then return end
		mailTo = Scanner.pendingMail.mailTo
		local mailItems = Scanner.pendingMail.items

		--grab our DB entry for the recipient if they even exist, if they don't then ignore
		local unitObj, mailRealm
		unitObj, mailTo, mailRealm = FindMailRecipient(mailTo)
		if not unitObj then return end

		if not unitObj.mailbox then unitObj.mailbox = {} end

		for i=1, #mailItems do
			local entry = mailItems[i]
			if entry.link then
				local link = Scanner.pendingMail.expires and BSYC:EncodeOpts({mailexp=Scanner.pendingMail.expires}, entry.link)
				tinsert(unitObj.mailbox, link or entry.link)
			end
			Debug(BSYC_DL.FINE, "SendMail-Add", mailTo, mailRealm, entry.name, entry.itemID, entry.link)
		end
		--another character's items changed, so the cached tooltip totals for them are stale
		if #mailItems > 0 then
			Data:ResetTooltipCache()
		end

		Scanner.pendingMail.mailTo = nil
		for i = #Scanner.pendingMail.items, 1, -1 do
			Scanner.pendingMail.items[i] = nil
		end
	end

	self:ResetTooltips()
end

function Scanner:SaveAuctionHouse()
	Debug(BSYC_DL.INFO, "SaveAuctionHouse", Unit.atAuction, BSYC.tracking.auction)
	if not Unit.atAuction or not BSYC.tracking.auction then return end
	if not BSYC.db.player.auction then BSYC.db.player.auction = {} end

	local slotItems = {}

	if not BSYC.IsLegacyAH then
		local numActiveAuctions = C_AuctionHouse.GetNumOwnedAuctions()

		--scan the auction house
		if (numActiveAuctions and numActiveAuctions > 0) then
			for ahIndex = 1, numActiveAuctions do

				--https://wow.gamepedia.com/API_C_AuctionHouse.GetOwnedAuctionInfo
				local itemObj = C_AuctionHouse.GetOwnedAuctionInfo(ahIndex)
				if itemObj and not isSafeTable(itemObj) then
					itemObj = nil
				end

				--we only want active auctions not sold one.  So check itemObj.status
				if itemObj and itemObj.timeLeftSeconds and itemObj.status == 0 then

					local expTime = time() + itemObj.timeLeftSeconds -- current Time + advance time in seconds to get expiration time and date
					local itemCount = itemObj.quantity or 1
					local parseLink

					if itemObj.itemLink then
						parseLink = BSYC:ParseItemLink(itemObj.itemLink, itemCount)
					elseif itemObj.itemKey and itemObj.itemKey.itemID then
						parseLink = BSYC:ParseItemLink(itemObj.itemKey.itemID, itemCount)
					end

					--keep the auctionID so the auction can be found again when it expires, sells or gets cancelled
					local encodeStr = parseLink and BSYC:EncodeOpts({auction=expTime, aid=itemObj.auctionID}, parseLink)
					if encodeStr then
						slotItems[#slotItems + 1] = encodeStr
					end
				end
			end
		end

	else
		--this is for WOW Classic Auction House
		local numActiveAuctions = GetNumAuctionItems and GetNumAuctionItems("owner") or 0

		--scan the auction house
		if (numActiveAuctions > 0) then
			for ahIndex = 1, numActiveAuctions do
				local name, _, count = GetAuctionItemInfo("owner", ahIndex)
				if name then
					local link = GetAuctionItemLink("owner", ahIndex)
					local timeLeft = GetAuctionItemTimeLeft("owner", ahIndex)
					if link and timeLeft and tonumber(timeLeft) then

						count = (count or 1)
						timeLeft = tonumber(timeLeft)

						if not timeLeft or timeLeft < 1 or timeLeft > 4 then timeLeft = 4 end --just in case

						--since classic doesn't return the exact time on old auction house, we got to add it manually
						--it only does short, long and very long
						local expTime = time() + AUCTION_TIMELEFT_SECONDS[timeLeft]
						local parseLink = BSYC:ParseItemLink(link, count)

						local encodeStr = parseLink and BSYC:EncodeOpts({auction=expTime}, parseLink)
						if encodeStr then
							slotItems[#slotItems + 1] = encodeStr
						end
					end
				end
			end
		end

	end

	BSYC.db.player.auction.bag = slotItems
	BSYC.db.player.auction.count = #slotItems
	BSYC.db.player.auction.lastscan = time()
	self:ResetTooltips()
end

local function GetAuctionItemName(link)
	local shortID = BSYC:GetShortItemID(link)
	local getItemInfo = BSYC.API.GetItemInfo
	if not shortID or not getItemInfo then return end
	return (getItemInfo(tonumber(shortID) or shortID))
end

--an auction that expires or gets cancelled is sent back to the mailbox, one that sold is just gone.
--auctionID is used when the client gives us one, the old auction house only gives us the item name.
function Scanner:RemoveAuction(auctionID, itemName, toMail)
	local auction = BSYC.db.player.auction
	if not auction or not auction.bag or (not auctionID and not itemName) then return end
	if auctionID then auctionID = tostring(auctionID) end

	local bag = auction.bag
	local found, foundExp

	for i = 1, #bag do
		local link, _, qOpts = BSYC:Split(bag[i])
		if link and qOpts then
			if auctionID then
				if qOpts.aid == auctionID then
					found = i
					break
				end
			elseif GetAuctionItemName(link) == itemName then
				--more than one auction of the same item, so take the one closest to expiring
				local exp = tonumber(qOpts.auction) or 0
				if not found or exp < foundExp then
					found, foundExp = i, exp
				end
			end
		end
	end
	Debug(BSYC_DL.INFO, "RemoveAuction", auctionID, itemName, toMail, found)
	if not found then return end

	local entry = table.remove(bag, found)
	auction.count = #bag

	if toMail and BSYC.tracking.mailbox then
		if not BSYC.db.player.mailbox then BSYC.db.player.mailbox = {} end
		--keep the item options (bonusIDs, pet data) but drop the auction ones
		local mailLink = BSYC:EncodeOpts({mailexp=time() + (MAIL_DAYS * 86400)}, entry, {auction=true, aid=true})
		if mailLink then
			tinsert(BSYC.db.player.mailbox, mailLink)
		end
	end

	self:ResetTooltips()
end

-- Helper: Update source player currency during transfer
local function UpdateSourcePlayerCurrency(sourceGUID, currencyID, transferCost)
	local _, _, _, _, _, name, realm = GetPlayerInfoByGUID(sourceGUID)
	Debug(BSYC_DL.INFO, "CurrencyTransferSourceUpt-1", name, realm, sourceGUID, currencyID, transferCost)

	if not name then return false end

	local player = Unit:GetPlayerInfo(true)
	local tmpRealm = player.realm --default to our current realm.  Because GetPlayerInfoByGUID() returns empty realm if sourceGUID is on the same server.

	--lets get the true realm name from localized for our DB
	--blizzard for some reason sends back an empty string instead of nil, so check for that
	if realm ~= nil and realm ~= '' then
		tmpRealm = Unit:GetTrueRealmName(realm)
	end

	local currencyObj = Data:GetPlayerCurrencyObj(name, tmpRealm, sourceGUID)
	if currencyObj and currencyObj[currencyID] and currencyObj[currencyID].count then
		-- GetCostToTransferCurrency returns the TOTAL amount deducted (amount + fee), not just the fee
		local originalCount = currencyObj[currencyID].count
		currencyObj[currencyID].count = originalCount - transferCost
		Debug(BSYC_DL.FINE, "CurrencyTransferSourceUpt-2", name, tmpRealm, sourceGUID, currencyID, transferCost, originalCount, currencyObj[currencyID].count)

		-- Validate that the currency count is not negative after transfer
		if currencyObj[currencyID].count < 0 then
			BSYC:Print("|cFFFF0000Warning:|r Currency transfer resulted in negative count for "..name.." ("..tmpRealm.."). CurrencyID: "..currencyID..", Original: "..originalCount..", Final: "..currencyObj[currencyID].count)
			-- Reset to 0 to prevent corruption
			currencyObj[currencyID].count = 0
		end
		return true
	else
		-- Provide more detailed error information
		local errorMsg = L.WarningCurrencyUpt.." "..name.." | "..tmpRealm
		if not currencyObj then
			errorMsg = errorMsg.." (Currency object not found)"
		elseif not currencyObj[currencyID] then
			errorMsg = errorMsg.." (Currency ID "..currencyID.." not found)"
		elseif not currencyObj[currencyID].count then
			errorMsg = errorMsg.." (Currency count is nil)"
		end
		BSYC:Print(errorMsg)
		Debug(BSYC_DL.WARN, "CurrencyTransferSourceUpt-Error", name, tmpRealm, sourceGUID, currencyID, transferCost, currencyObj)
	end
	return false
end

-- Helper: Update current player currency during transfer
local function UpdateCurrentPlayerCurrency(currencyID)
	local getCurrencyInfo = BSYC.API and BSYC.API.GetCurrencyInfo
	local currencyData = getCurrencyInfo and getCurrencyInfo(currencyID)

	if currencyData and currencyData.quantity then
		Debug(BSYC_DL.INFO, "CurrencyTransferPlayerUpt", currencyID, currencyData.quantity)
		--lets try to individually update the currency
		if BSYC.db.player.currency[currencyID] then
			BSYC.db.player.currency[currencyID].count = currencyData.quantity
			return true
		end
	end
	return false
end

function Scanner:ProcessCurrencyTransfer(doCurrentPlayer, sourceGUID, currencyID, transferCost)
	if not BSYC.tracking.currency then return end

	--update the source player
	if not doCurrentPlayer and sourceGUID and not Scanner.currencyTransferInProgress then
		Scanner.currencyTransferInProgress = true
		Scanner.lastCurrencyID = currencyID
		transferCost = transferCost or 0

		local success = UpdateSourcePlayerCurrency(sourceGUID, currencyID, transferCost)
		self:ResetTooltips()

		if success then
			--do not process below as we wait for the CURRENCY_TRANSFER_LOG_UPDATE to process the player
			return
		end

	elseif doCurrentPlayer and Scanner.lastCurrencyID > 0 and Scanner.currencyTransferInProgress then
		--update the current player
		local success = UpdateCurrentPlayerCurrency(Scanner.lastCurrencyID)
		if not success then
			--something went wrong so lets just scan the entire thing
			Scanner:SaveCurrency(false)
		end
	end

	Scanner.currencyTransferInProgress = false
	Scanner.lastCurrencyID = 0
	self:ResetTooltips()
end

--the currency list can still be empty right after login, try again a few times before leaving it to CURRENCY_DISPLAY_UPDATE
local CURRENCY_MAX_RETRIES = 5

local function RetryCurrencyScan(self, reason)
	self.currencyRetries = (self.currencyRetries or 0) + 1
	if self.currencyRetries <= CURRENCY_MAX_RETRIES then
		Debug(BSYC_DL.INFO, "SaveCurrency", "Retry", self.currencyRetries, reason)
		BSYC:StartTimer("SaveCurrency_Retry", 2, Scanner, "SaveCurrency", false)
	else
		Debug(BSYC_DL.WARN, "SaveCurrency", "Max retries reached, waiting for CURRENCY_DISPLAY_UPDATE", reason)
		self.currencyRetries = nil
	end
end

--C_CurrencyInfo.ExpandCurrencyList takes true/false, the older global used on Classic takes 1/0
local function ExpandCurrencyHeader(expandCurrencyList, index, expand)
	local currencyInfo = _G.C_CurrencyInfo
	if currencyInfo and currencyInfo.ExpandCurrencyList == expandCurrencyList then
		return pcall(expandCurrencyList, index, expand)
	end
	return pcall(expandCurrencyList, index, expand and 1 or 0)
end

-- Helper: Expand all currency headers, returns the ones we opened so they can be closed again after the scan.
-- Expanding a header adds its currencies right after it, so a single pass forward also reaches any headers inside it.
local function ExpandAllCurrencyHeaders(expandCurrencyList, getCurrencyListSize, getCurrencyListInfo)
	local expanded = {}
	if not expandCurrencyList then return expanded end

	Scanner.isScanningCurrency = true
	local index = 1
	while index <= (getCurrencyListSize() or 0) and index <= 2000 do
		--Retail returns a table; Classic/WotLK can return multiple values.
		local currencyInfoOrName, isHeaderFlag, isHeaderExpandedFlag = getCurrencyListInfo(index)
		if currencyInfoOrName then
			local isHeader, isExpanded
			if type(currencyInfoOrName) == "table" then
				isHeader = currencyInfoOrName.isHeader
				isExpanded = currencyInfoOrName.isHeaderExpanded
			else
				isHeader = isHeaderFlag
				isExpanded = isHeaderExpandedFlag
			end
			if isHeader and not isExpanded then
				local ok, err = ExpandCurrencyHeader(expandCurrencyList, index, true)
				if ok then
					expanded[#expanded + 1] = index
				else
					Debug(BSYC_DL.WARN, "SaveCurrency", "expandCurrencyList failed at index", index, "error:", tostring(err))
				end
			end
		end
		index = index + 1
	end
	Scanner.isScanningCurrency = false

	return expanded
end

--put the currency window back the way the player had it, last header first so the earlier indexes stay valid
local function CollapseCurrencyHeaders(expandCurrencyList, expanded)
	if #expanded == 0 then return end
	Scanner.isScanningCurrency = true
	for i = #expanded, 1, -1 do
		ExpandCurrencyHeader(expandCurrencyList, expanded[i], false)
	end
	Scanner.isScanningCurrency = false
end

-- Helper: Process a single currency list entry
local function ProcessCurrencyListEntry(getCurrencyListInfo, getCurrencyListLink, index, lastHeader, slotItems)
	--Retail (C_CurrencyInfo.GetCurrencyListInfo) returns a table.
	--Classic (GetCurrencyListInfo) returns multiple values:
	--name, isHeader, isHeaderExpanded, isTypeUnused, isShowInBackpack, count, extraCurrencyType, iconFileID
	local currencyInfoOrName, isHeaderFlag, isHeaderExpandedFlag, _, _, count, extraCurrencyType, iconFileID = getCurrencyListInfo(index)

	-- Handle nil returns from getCurrencyListInfo - can happen due to race conditions
	if not currencyInfoOrName then
		return lastHeader, 0
	end

	local currName, isHeader, _, currQuantity, currIcon = UnpackCurrencyInfo(currencyInfoOrName, isHeaderFlag, isHeaderExpandedFlag, count, extraCurrencyType, iconFileID)

	if not currName then
		return lastHeader, 0
	end

	if isHeader then
		return currName, 0
	else
		local currencyID
		if getCurrencyListLink then
			local link = getCurrencyListLink(index)
			currencyID = BSYC:GetShortCurrencyID(link)
		end

		--Some clients can return nil links sporadically; treat those as headers to preserve grouping behavior.
		if not currencyID then
			return currName, 0
		elseif currencyID and not slotItems[currencyID] then --make sure we don't do the same currency twice
			slotItems[currencyID] = {
				name = currName,
				header = lastHeader,
				count = currQuantity,
				icon = currIcon,
			}
			return lastHeader, 1
		end
	end

	return lastHeader, 0
end

--a single currency changed and we already have it saved, just update the amount instead of scanning the whole list
function Scanner:UpdateCurrency(currencyID, quantity)
	if not BSYC.tracking.currency then return false end
	currencyID, quantity = tonumber(currencyID), tonumber(quantity)
	if not currencyID or not quantity then return false end

	local currency = BSYC.db.player and BSYC.db.player.currency
	local entry = currency and currency[currencyID]
	if not entry then return false end

	if entry.count ~= quantity then
		entry.count = quantity
		self:ResetTooltips()
	end
	return true
end

function Scanner:SaveCurrency(showDebug)
	if not BSYC:CanDoCurrency() then
		return false
	end
	if Unit:InCombatLockdown() then
		return false
	end

	local player = Unit:GetPlayerInfo(true)

	if showDebug then Debug(BSYC_DL.INFO, "SaveCurrency", BSYC.tracking.currency, player and player.name, player and player.realm) end --this function gets spammed like crazy sometimes, so only show debug when requested
	if not BSYC.tracking.currency then
		return false
	end

	local lastHeader
	local slotItems = {}

	--WOTLK still doesn't have all the correct C_CurrencyInfo functions
	local getCurrencyListSize = BSYC.API and BSYC.API.GetCurrencyListSize
	local getCurrencyListInfo = BSYC.API and BSYC.API.GetCurrencyListInfo
	local getCurrencyListLink = BSYC.API and BSYC.API.GetCurrencyListLink
	local expandCurrencyList = BSYC.API and BSYC.API.ExpandCurrencyList

	if not getCurrencyListSize or not getCurrencyListInfo then
		Debug(BSYC_DL.WARN, "SaveCurrency", "Currency API not available")
		return false
	end

	--first lets expand everything just in case (supports both retail-table and classic multi-return APIs)
	local expandedHeaders = ExpandAllCurrencyHeaders(expandCurrencyList, getCurrencyListSize, getCurrencyListInfo)

	local currencyCount = 0

	-- Re-fetch listSize as it may have changed during expansion
	local listSize = getCurrencyListSize()

	--an empty list here means the currency list isn't loaded, keep what we already have saved instead of wiping it
	if not listSize or listSize == 0 then
		CollapseCurrencyHeaders(expandCurrencyList, expandedHeaders)
		Debug(BSYC_DL.WARN, "SaveCurrency", "Empty currency list, keeping saved currencies")
		RetryCurrencyScan(self, "Empty currency list")
		return false
	end
	self.currencyRetries = nil

	for i = 1, listSize do
		local newLastHeader, count = ProcessCurrencyListEntry(getCurrencyListInfo, getCurrencyListLink, i, lastHeader, slotItems)
		lastHeader = newLastHeader
		currencyCount = currencyCount + count
	end

	CollapseCurrencyHeaders(expandCurrencyList, expandedHeaders)

	if showDebug then Debug(BSYC_DL.INFO, "SaveCurrency -> (Index & Saved) CurrencyCount=",currencyCount, player and player.name, "listSize=", listSize) end --this function gets spammed like crazy sometimes, so only show debug when requested

	if not player or not BSYC.db or not BSYC.db.player then
		return true
	end

	BSYC.db.player.currency = slotItems
	self:ResetTooltips()
	return true
end

function Scanner:SaveProfessions(bypassCleanup)
	Debug(BSYC_DL.INFO, "SaveProfessions", BSYC.tracking.professions)
	if not BSYC:CanDoProfessions() then return end
	if not BSYC.tracking.professions then return end

	if not BSYC.db.player.professions then BSYC.db.player.professions = {} end

	local player = Unit:GetPlayerInfo(true)
	Debug(BSYC_DL.INFO, "SaveProfessions: Called for player =", player and player.name)

	-- Retail (Dragonflight+): Uses C_TradeSkillUI
	-- Classic/TBC/Wrath: Uses GetTradeSkillInfo/GetCraftInfo APIs
	if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
		self:SaveProfessionsRetail(player.name)
	elseif GetNumTradeSkills then
		self:SaveProfessionsClassic(player.name)
	end

	--grab archaeology, fishing (shared between Retail and Classic)
	--first aid was removed in battle for azeroth
	local _, _, archaeology, fishing = GetProfessions()

	local function StoreSecondaryProfession(profIndex)
		if not profIndex then return end
		local name, _, rank, maxRank, _, _, skillLine = GetProfessionInfo(profIndex)
		if not name or not skillLine then return end

		BSYC.db.player.professions[skillLine] = BSYC.db.player.professions[skillLine] or {}
		local parentIDSlot = BSYC.db.player.professions[skillLine]
		parentIDSlot.name = name
		parentIDSlot.skillLineCurrentLevel = rank
		parentIDSlot.skillLineMaxLevel = maxRank
	end

	StoreSecondaryProfession(archaeology)
	StoreSecondaryProfession(fishing)

	--as a precaution lets do a tradeskill cleanup just in case
	if not bypassCleanup then
		self:CleanupProfessions()
	end
end

-- Helper: Validate profession context (not linked, guild, or NPC)
local function ValidateProfessionContext()
	if C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked() then
		return false
	end
	if C_TradeSkillUI.IsTradeSkillGuild and C_TradeSkillUI.IsTradeSkillGuild() then
		return false
	end
	if C_TradeSkillUI.IsNPCCrafting and C_TradeSkillUI.IsNPCCrafting() then
		return false
	end
	return true
end

-- Helper: Get profession info with fallback to GetProfessions
local function GetProfessionInfoWithFallback()
	-- Try base profession info first
	local baseInfo = C_TradeSkillUI.GetBaseProfessionInfo()
	if baseInfo and isSafeTable(baseInfo) and baseInfo.professionID then
		return baseInfo.professionID, baseInfo.professionName
	end

	-- Try child profession info
	local professionInfo = C_TradeSkillUI.GetChildProfessionInfo()
	if professionInfo and isSafeTable(professionInfo) and professionInfo.parentProfessionID then
		return professionInfo.parentProfessionID, professionInfo.parentProfessionName
	end

	-- Fallback: Try to get profession info from GetProfessions()
	local prof1, prof2, prof3 = GetProfessions()
	local professions = {prof1, prof2, prof3}

	for _, profIndex in ipairs(professions) do
		if profIndex then
			local name, _, _, _, _, _, skillLineID, _, _, _, className = GetProfessionInfo(profIndex)
			-- Skip secondary professions (fishing, archaeology) as they're handled elsewhere
			if skillLineID and name and className ~= "Secondary" then
				-- Check if this profession matches what we have in the trade skill window
				-- by checking if we have recipes for it
				Scanner.recipeIDs = Scanner.recipeIDs or {}
				if Scanner.recipeIDs and #Scanner.recipeIDs > 0 then
					-- We have recipes open, so this is likely the active profession
					return skillLineID, name
				end
			end
		end
	end

	return nil, nil
end

-- Helper: Get skill line rank/max for a profession (Retail)
local function GetProfessionLevelsForSkillLine(skillLineID, skillLineName)
	if not skillLineID then return nil, nil end

	local rank, maxRank

	-- Prefer direct skill line lookup when available (Retail)
	if C_TradeSkillUI and C_TradeSkillUI.GetProfessionInfoBySkillLineID then
		local info = C_TradeSkillUI.GetProfessionInfoBySkillLineID(skillLineID)
		if info and isSafeTable(info) then
			rank = info.skillLineCurrentLevel or info.professionLevel or info.skillLineLevel
			maxRank = info.skillLineMaxLevel or info.professionMaxLevel
		end
	end

	-- Fallback: match via GetProfessions/GetProfessionInfo
	if not rank or not maxRank then
		local prof1, prof2, archaeology, fishing, cooking, firstAid = GetProfessions()
		for _, profIndex in ipairs({prof1, prof2, archaeology, fishing, cooking, firstAid}) do
			if profIndex then
				local name, _, curRank, curMaxRank, _, _, skillLine = GetProfessionInfo(profIndex)
				if skillLine and skillLine == skillLineID then
					rank, maxRank = curRank, curMaxRank
					break
				end
				if not rank and name and skillLineName and name:lower() == skillLineName:lower() then
					rank, maxRank = curRank, curMaxRank
				end
			end
		end
	end

	return rank, maxRank
end

-- Helper: Process a single profession category
local function ProcessProfessionCategory(categoryID, parentIDSlot, catCheck, orderIndex, categoryCount, recipeCategories)
	local categoryData = C_TradeSkillUI.GetCategoryInfo(categoryID)
	if not categoryData or not categoryData.categoryID then
		return orderIndex, categoryCount
	end

	-- process it if it has a skill level, or if any of our recipes are in this category
	local shouldProcess = (categoryData.skillLineCurrentLevel and categoryData.skillLineCurrentLevel > 0) or recipeCategories[categoryID]

	if shouldProcess then
		parentIDSlot.categories = parentIDSlot.categories or {}

		--Legion Engineering, Cateclysm Engineering, etc...
		parentIDSlot.categories[categoryID] = parentIDSlot.categories[categoryID] or {}
		local subCatSlot = parentIDSlot.categories[categoryID]

		--always overwrite because we can have a different level or name then last time
		subCatSlot.name = categoryData.name
		subCatSlot.skillLineCurrentLevel = categoryData.skillLineCurrentLevel
		subCatSlot.skillLineMaxLevel = categoryData.skillLineMaxLevel

		if not catCheck[categoryID] then
			orderIndex = orderIndex + 1
			subCatSlot.orderIndex = orderIndex
			catCheck[categoryID] = orderIndex

			categoryCount = categoryCount + 1
		end
	end

	return orderIndex, categoryCount
end

local function CountCategories(categories)
	if not categories then return 0 end
	local count = 0
	for _ in pairs(categories) do
		count = count + 1
	end
	return count
end

-- Helper: Collect all profession recipes by category
local function CollectProfessionRecipes(parentIDSlot, catCheck, recipeInfos)
	local recipesByCategory = {}
	local seenRecipeIDs = {}
	local recipeCount = 0

	--store the recipes
	for i = 1, #recipeInfos do
		local recipeData = recipeInfos[i]
		if recipeData then
			if recipeData.learned then
				local categoryID = recipeData.categoryID

				-- In modern WoW (The War Within+), GetCategories() may not return all categoryIDs
				-- So we need to create categories dynamically from recipe data
				if categoryID then
					-- Create the category slot if it doesn't exist
					if not parentIDSlot.categories then
						parentIDSlot.categories = {}
					end
					if not parentIDSlot.categories[categoryID] then
						-- Get category info for this recipe's category
						local catInfo = C_TradeSkillUI.GetCategoryInfo(categoryID)

						parentIDSlot.categories[categoryID] = {
							name = catInfo and catInfo.name or "Unknown",
							skillLineCurrentLevel = catInfo and catInfo.skillLineCurrentLevel,
							skillLineMaxLevel = catInfo and catInfo.skillLineMaxLevel,
							orderIndex = catCheck[categoryID] or (#parentIDSlot.categories + 1)
						}
					end

					if recipeData.recipeID and not seenRecipeIDs[recipeData.recipeID] then
						seenRecipeIDs[recipeData.recipeID] = true

						local recipeList = recipesByCategory[categoryID]
						if not recipeList then
							recipeList = {}
							recipesByCategory[categoryID] = recipeList
						end
						recipeList[#recipeList + 1] = tostring(recipeData.recipeID)

						recipeCount = recipeCount + 1
					end
				end
			end
		end
	end

	return recipesByCategory, recipeCount
end

-- Retail (Dragonflight+) profession saving using C_TradeSkillUI
function Scanner:SaveProfessionsRetail(playerName)
	Debug(BSYC_DL.INFO, "SaveProfessionsRetail", playerName)

	if not ValidateProfessionContext() then
		return
	end

	local catCheck = {}
	local orderIndex = 0

	-- Wrap GetAllRecipeIDs in pcall to handle potential errors
	local okGetAll, recipeIDs = pcall(C_TradeSkillUI.GetAllRecipeIDs)
	if not okGetAll or not recipeIDs then
		recipeIDs = {}
	end
	Scanner.recipeIDs = recipeIDs

	local parentSkillLineID, parentSkillLineName = GetProfessionInfoWithFallback()

	if not parentSkillLineID or not parentSkillLineName then
		return
	end

	-- Declare categoryCount outside the if block so it's accessible at the end of the function
	local categoryCount = 0

	--create the categories, sometimes we have professions with no recipes.  We want to store this anyways
	-- GetCategories returns vararg, so we need to wrap it in a function and use pcall properly
	local okCats, categories = pcall(function() return {C_TradeSkillUI.GetCategories()} end)
	if not okCats or not categories or type(categories) ~= "table" then
		categories = {}
	end

	--always refresh the DB to prevent old data from remaining
	BSYC.db.player.professions[parentSkillLineID] = {}
	BSYC.db.player.professions[parentSkillLineID].name = parentSkillLineName
	local parentIDSlot = BSYC.db.player.professions[parentSkillLineID]

	-- store parent skill line level info so the professions list can display it
	local parentRank, parentMaxRank = GetProfessionLevelsForSkillLine(parentSkillLineID, parentSkillLineName)
	if parentRank then parentIDSlot.skillLineCurrentLevel = parentRank end
	if parentMaxRank then parentIDSlot.skillLineMaxLevel = parentMaxRank end

	--grab the recipe info once, a profession can have well over a thousand recipes
	local recipeInfos, recipeCategories = {}, {}
	for i = 1, #recipeIDs do
		local recipeData = C_TradeSkillUI.GetRecipeInfo(recipeIDs[i])
		if recipeData then
			recipeInfos[#recipeInfos + 1] = recipeData
			if recipeData.categoryID then
				recipeCategories[recipeData.categoryID] = true
			end
		end
	end

	for _, categoryID in ipairs(categories) do
		orderIndex, categoryCount = ProcessProfessionCategory(categoryID, parentIDSlot, catCheck, orderIndex, categoryCount, recipeCategories)
	end

	local recipesByCategory, recipeCount = CollectProfessionRecipes(parentIDSlot, catCheck, recipeInfos)

	--finalize recipe strings using the existing DB format: "|<id>|<id>|..."
	local recipeStringCount = 0
	for categoryID, recipeList in pairs(recipesByCategory) do
		local subCatSlot = parentIDSlot.categories and parentIDSlot.categories[categoryID]
		if subCatSlot and recipeList and #recipeList > 0 then
			subCatSlot.recipes = "|" .. tconcat(recipeList, "|")
			recipeStringCount = recipeStringCount + 1
		end
	end

	-- store summary counts for list display
	parentIDSlot.recipeCount = recipeCount
	parentIDSlot.categoryCount = CountCategories(parentIDSlot.categories)
	Debug(BSYC_DL.INFO, "SaveProfessionsRetail [Complete]", playerName)
end

-- Helper: Find profession skill line from GetProfessions
local function FindProfessionSkillLine(professionName, numTradeSkills)
	local prof1, prof2 = GetProfessions()
	if not prof1 and not prof2 then
		return nil, nil, nil
	end

	-- Try to find matching profession from GetProfessions()
	-- GetTradeSkillLine() may return "UNKNOWN" while GetProfessionInfo() returns the real name
	for _, profIndex in ipairs({prof1, prof2}) do
		if profIndex then
			local name, _, rank, maxRank, _, _, skillLine = GetProfessionInfo(profIndex)
			if name then
				-- Try exact match first
				if name:lower() == professionName:lower() then
					return tostring(skillLine), rank, maxRank
				end
			end
		end
	end

	-- If exact match failed, try matching against first recipe name
	-- GetTradeSkillInfo(1) often returns the profession name as the first entry
	for i = 1, numTradeSkills do
		local skillName, skillType = GetTradeSkillInfo(i)
		if skillName and skillType ~= "header" and skillType ~= "subheader" then
			-- Found first actual recipe, try matching against it
			for _, profIndex in ipairs({prof1, prof2}) do
				if profIndex then
					local name, _, rank, maxRank, _, _, skillLine = GetProfessionInfo(profIndex)
					if name and (skillName:lower():find(name:lower(), 1, true) or name:lower():find(skillName:lower(), 1, true)) then
						return tostring(skillLine), rank, maxRank
					end
				end
			end
		end
	end

	return nil, nil, nil
end

-- Helper: Collect classic recipes
local function CollectClassicRecipes(numTradeSkills)
	local tmpRecipe = {}
	local recipeList = {}
	Scanner.recipeIDs = Scanner.recipeIDs or {}

	for i = 1, numTradeSkills do
		local skillName, skillType = GetTradeSkillInfo(i)
		-- Skip headers and subheaders, only collect actual recipes
		if skillName and skillType ~= "header" and skillType ~= "subheader" then
			local recipeID
			local linkType  -- Track link type: "enchant", "item", or nil (trade links are skipped)

			-- Try GetTradeSkillRecipeLink first (Wrath/Cata+)
			-- Note: We skip trade: links as they're not useful for tooltip display
			local recipeLink = GetTradeSkillRecipeLink and GetTradeSkillRecipeLink(i)
			if recipeLink then
				-- Check for enchant: link first (Classic Enchanting)
				recipeID = tonumber(recipeLink:match("enchant:(%d+)"))
				if recipeID then
					linkType = "enchant"
				end
				-- trade: links are skipped - not useful for tooltips
			end

			-- Fallback: Use GetTradeSkillItemLink (works on all Classic servers)
			if not recipeID then
				local itemLink = GetTradeSkillItemLink(i)
				if itemLink then
					-- Try item: pattern first (most Classic professions)
					recipeID = tonumber(itemLink:match("item:(%d+)"))
					if recipeID then
						linkType = "item"
					else
						-- Try enchant: pattern (Classic Enchanting)
						recipeID = tonumber(itemLink:match("enchant:(%d+)"))
						if recipeID then
							linkType = "enchant"
						end
					end
				end
			end

			if recipeID and not tmpRecipe[recipeID] then
				tmpRecipe[recipeID] = true
				Scanner.recipeIDs[recipeID] = true
				-- Store as table with id and linkType for proper tooltip handling
				recipeList[#recipeList + 1] = tostring(recipeID) .. (linkType and ":" .. linkType or "")
			end
		end
	end

	return recipeList, #recipeList
end

-- Helper: Save classic profession data to DB
local function SaveClassicProfessionData(professionSkillLine, professionName, professionRank, professionMaxRank, recipeList, recipeCount)
	-- Check for duplicate entries with "UNKNOWN" name and remove them
	-- This can happen when GetTradeSkillLine() returns "UNKNOWN" but GetProfessionInfo() returns the real name
	for skillLineKey, profData in pairs(BSYC.db.player.professions) do
		if profData.isClassic and profData.name == "UNKNOWN" and skillLineKey ~= professionSkillLine then
			-- Check if this UNKNOWN entry has the same recipe count (likely a duplicate)
			if profData.recipeCount == recipeCount then
				BSYC.db.player.professions[skillLineKey] = nil
				Debug(BSYC_DL.INFO, "SaveProfessionsClassic - Removed duplicate UNKNOWN entry:", skillLineKey)
			end
		end
	end

	-- Save to DB
	BSYC.db.player.professions[professionSkillLine] = {}
	BSYC.db.player.professions[professionSkillLine].name = professionName
	BSYC.db.player.professions[professionSkillLine].skillLineCurrentLevel = professionRank or 0
	BSYC.db.player.professions[professionSkillLine].skillLineMaxLevel = professionMaxRank or 0
	BSYC.db.player.professions[professionSkillLine].isClassic = true

	local categoryID = professionSkillLine
	BSYC.db.player.professions[professionSkillLine].categories = {}
	BSYC.db.player.professions[professionSkillLine].categories[categoryID] = {
		name = professionName,
		skillLineCurrentLevel = professionRank or 0,
		skillLineMaxLevel = professionMaxRank or 0,
		orderIndex = 1,
		recipes = "|" .. tconcat(recipeList, "|")
	}
	BSYC.db.player.professions[professionSkillLine].categoryCount = 1
	BSYC.db.player.professions[professionSkillLine].recipeCount = recipeCount
end

-- Classic (Vanilla/TBC/Wrath) profession saving using GetTradeSkillInfo
-- https://warcraft.wiki.gg/wiki/API_GetTradeSkillInfo
function Scanner:SaveProfessionsClassic(playerName)
	Debug(BSYC_DL.INFO, "SaveProfessionsClassic: START", playerName)

	local numTradeSkills = GetNumTradeSkills()
	if not numTradeSkills or numTradeSkills == 0 then return end

	-- Get profession name from GetTradeSkillLine() (may return "UNKNOWN" on some servers)
	local professionName = GetTradeSkillLine()
	if not professionName then return end

	-- Get skillLine, rank, and maxRank from GetProfessions()
	local professionSkillLine, professionRank, professionMaxRank = FindProfessionSkillLine(professionName, numTradeSkills)

	-- Fallback for Classic Era: Use a hash of the profession name as skillLine
	-- This is needed because GetProfessions() doesn't work on some Classic servers
	if not professionSkillLine then
		local hash = 0
		for i = 1, #professionName do
			hash = (hash * 31 + string.byte(professionName, i)) % 0x100000000
		end
		professionSkillLine = tostring(hash)
		professionName = GetTradeSkillLine() or professionName
	end

	-- Collect recipes
	local recipeList, recipeCount = CollectClassicRecipes(numTradeSkills)

	if recipeCount == 0 then return end

	SaveClassicProfessionData(professionSkillLine, professionName, professionRank, professionMaxRank, recipeList, recipeCount)

	Debug(BSYC_DL.INFO, "SaveProfessionsClassic [Complete] -", professionName, recipeCount, "recipes saved")
end

--Classic Era and TBC use a separate Craft window for Enchanting, the trade skill functions don't see those recipes
function Scanner:SaveCraftProfession()
	Debug(BSYC_DL.INFO, "SaveCraftProfession", BSYC.tracking.professions)
	if not BSYC:CanDoProfessions() or not BSYC.tracking.professions then return end
	if not GetNumCrafts or not GetCraftInfo or not GetCraftItemLink or not GetCraftDisplaySkillLine then return end

	local numCrafts = GetNumCrafts()
	if not numCrafts or numCrafts == 0 then return end

	--Beast Training uses the Craft window too, but it isn't a profession and has no skill line
	local professionName, professionRank, professionMaxRank = GetCraftDisplaySkillLine()
	if not professionName then return end

	local professionSkillLine, rank, maxRank = FindProfessionSkillLine(professionName, 0)
	if professionSkillLine then
		professionRank, professionMaxRank = rank or professionRank, maxRank or professionMaxRank
	else
		local hash = 0
		for i = 1, #professionName do
			hash = (hash * 31 + string.byte(professionName, i)) % 0x100000000
		end
		professionSkillLine = tostring(hash)
	end

	local recipeList, seen = {}, {}
	for i = 1, numCrafts do
		local craftName, _, craftType = GetCraftInfo(i)
		if craftName and craftType ~= "header" then
			local link = GetCraftItemLink(i)
			local recipeID = link and tonumber(link:match("enchant:(%d+)"))
			if recipeID and not seen[recipeID] then
				seen[recipeID] = true
				recipeList[#recipeList + 1] = tostring(recipeID)..":enchant"
			end
		end
	end
	if #recipeList == 0 then return end

	if not BSYC.db.player.professions then BSYC.db.player.professions = {} end
	SaveClassicProfessionData(professionSkillLine, professionName, professionRank, professionMaxRank, recipeList, #recipeList)
	Debug(BSYC_DL.INFO, "SaveCraftProfession [Complete] -", professionName, #recipeList, "recipes saved")
end

function Scanner:CleanupProfessions()
	Debug(BSYC_DL.INFO, "CleanupProfessions", BSYC.tracking.professions)
	if not BSYC:CanDoProfessions() then return end
	if not BSYC.tracking.professions then return end
	if not BSYC.db.player or not BSYC.db.player.professions then return end

	--lets remove unlearned tradeskills
	local tmpList = {}

	local prof1, prof2, archaeology, fishing, cooking, firstAid = GetProfessions()
	local hasPrimaryProfessions = prof1 or prof2

	local function TrackProfession(prof)
		if not prof then return end
		local name, _, _, _, _, _, skillLine = GetProfessionInfo(prof)
		if name and skillLine then
			tmpList[tostring(skillLine)] = name
		end
	end

	TrackProfession(prof1)
	TrackProfession(prof2)
	TrackProfession(archaeology)
	TrackProfession(fishing)
	TrackProfession(cooking)
	TrackProfession(firstAid)

	-- Only clean up if GetProfessions() actually returns data (not all Classic servers support it)
	if hasPrimaryProfessions then
		for k in pairs(BSYC.db.player.professions) do
			-- Convert k to string for comparison since tmpList uses string keys
			if not tmpList[tostring(k)] then
				--it's an unlearned or unused tradeskill, lets remove it
				BSYC.db.player.professions[k] = nil
			end
		end
	end
end
