--[[
	events.lua
		Event module for BagSync, captures and processes events

		BagSync - All Rights Reserved - (c) 2025
		License included with addon.

--]]

local BSYC = select(2, ...) --grab the addon namespace
local Events = BSYC:NewModule("Events")
local Unit = BSYC:GetModule("Unit")
local Scanner = BSYC:GetModule("Scanner")
local L = BSYC.L

-- Cache frequently accessed global references
local hooksecurefunc = _G.hooksecurefunc
local C_GuildInfo = _G.C_GuildInfo
local GuildRoster = _G.GuildRoster
local C_CurrencyInfo = _G.C_CurrencyInfo
local C_TradeSkillUI = _G.C_TradeSkillUI
local IsReagentBankUnlocked = _G.IsReagentBankUnlocked
local CanUseVoidStorage = _G.CanUseVoidStorage
local GetVoidItemInfo = _G.GetVoidItemInfo
local CanGuildBankRepair = _G.CanGuildBankRepair
local GetNumGuildBankTabs = _G.GetNumGuildBankTabs
local GetGuildBankTabInfo = _G.GetGuildBankTabInfo
local QueryGuildBankTab = _G.QueryGuildBankTab
local GetCurrentGuildBankTab = _G.GetCurrentGuildBankTab or _G.GetCurrentGuildTab
local GetMoney = _G.GetMoney
local GetCursorMoney = _G.GetCursorMoney
local GetPlayerTradeMoney = _G.GetPlayerTradeMoney
local next = _G.next
local pairs = _G.pairs
local GetTime = _G.GetTime

local StartTimer = BSYC.StartTimer
local StopTimer = BSYC.StopTimer
local Print = BSYC.Print

local UnitGetPlayerInfo = Unit.GetPlayerInfo

-- Scanner methods used by the event handlers
local ScannerSaveBag = Scanner.SaveBag
local ScannerSaveWarbandBank = Scanner.SaveWarbandBank
local ScannerSaveWarbandBankMoney = Scanner.SaveWarbandBankMoney
local ScannerSaveBank = Scanner.SaveBank
local ScannerSaveMailbox = Scanner.SaveMailbox
local ScannerSendMail = Scanner.SendMail
local ScannerSaveVoidBank = Scanner.SaveVoidBank
local ScannerSaveGuildBank = Scanner.SaveGuildBank
local ScannerSaveGuildBankMoney = Scanner.SaveGuildBankMoney
local ScannerSaveAuctionHouse = Scanner.SaveAuctionHouse
local ScannerProcessCurrencyTransfer = Scanner.ProcessCurrencyTransfer
local ScannerGetBagSlots = Scanner.GetBagSlots

local function Debug(level, ...)
	if BSYC.DEBUG then BSYC.DEBUG(level, "Events", ...) end
end

-- register a hook only once, and only if the function exists on this client
local function GenericHook(self, hookKey, targetTable, funcName, handler)
	if self[hookKey] or not hooksecurefunc then return end
	if type((targetTable or _G)[funcName]) ~= "function" then return end
	self[hookKey] = true

	if targetTable then
		hooksecurefunc(targetTable, funcName, handler)
	else
		hooksecurefunc(funcName, handler)
	end
end

--Crafting can pull reagents straight out of the bank and warband bank without the bank being open.  Those updates come in
--while we aren't at the bank, so hold onto them and save them once the craft goes through.
local CRAFT_BANK_WINDOW = 2
local craftTime = 0
local closedBankPending = {}
local closedBankAllowed = {}

local function IsCraftingFromBank()
	return BSYC.IsBankTabsActive and (GetTime() - craftTime) <= CRAFT_BANK_WINDOW
end

--only read a bank bag while the bank is closed if the client still has its slots, otherwise we would wipe it
local function SaveClosedBankBag(bagid)
	local getNumSlots = BSYC.API.GetContainerNumSlots
	local numSlots = getNumSlots and getNumSlots(bagid)
	if not numSlots or numSlots < 1 then return false end
	ScannerSaveBag(Scanner, "bank", bagid)
	return true
end

local function IsBankContainer(bagid)
	return Scanner.IsBank(Scanner, bagid) or Scanner.IsBankBag(Scanner, bagid)
end

local function ProcessQueuedBag(bagid)
	if Scanner.IsBackpack(Scanner, bagid) or Scanner.IsBackpackBag(Scanner, bagid) or
	   Scanner.IsKeyring(Scanner, bagid) or Scanner.IsReagentBag(Scanner, bagid) then
		ScannerSaveBag(Scanner, "bag", bagid)
		return true
	end

	local allowClosed = closedBankAllowed[bagid]
	closedBankAllowed[bagid] = nil

	if IsBankContainer(bagid) then
		if Unit.atBank then
			ScannerSaveBag(Scanner, "bank", bagid)
			return true
		end
		if allowClosed then
			return SaveClosedBankBag(bagid)
		end
		return false
	end

	if Scanner.IsWarbandBank(Scanner, bagid) then
		-- Warband bank updates are processed but not counted in totalProcessed to preserve legacy debug output.
		ScannerSaveWarbandBank(Scanner, bagid, allowClosed)
	end

	return false
end

-- Helper to register one-liner event handlers that just call Scanner methods
local function RegisterScannerEventHandler(self, eventName, scannerMethod)
	self:RegisterEvent(eventName, function()
		Scanner[scannerMethod](Scanner)
	end)
end

-- Helper to queue bag updates for issue #458
local cachedBagMin, cachedBagMax

local function QueueBagUpdates()
	Debug(BSYC_DL.SL3, "QueueBagUpdates", "Queueing bag updates for rescan")

	if not cachedBagMin or not cachedBagMax then
		cachedBagMin, cachedBagMax = ScannerGetBagSlots(Scanner, "bag")
	end

	for i = cachedBagMin, cachedBagMax do
		Events:BAG_UPDATE(nil, i)
	end
	if BSYC.IsReagentBagActive then
		Events:BAG_UPDATE(nil, Enum.BagIndex.ReagentBag)
	end
end

-- Helper to queue profession scan with debouncing
function Events:QueueProfessionUpdate()
	Debug(BSYC_DL.INFO, "QueueProfessionUpdate: Queuing scan with 1s delay")
	StartTimer(BSYC, "ProfessionScan", 1, Scanner, "SaveProfessions")
end

function Events:QueueCraftUpdate()
	StartTimer(BSYC, "CraftScan", 1, Scanner, "SaveCraftProfession")
end

function Events:OnEnable()
	Debug(BSYC_DL.INFO, "OnEnable")

	self.SpamBagQueue = self.SpamBagQueue or {}
	self.SpamBagTotal = self.SpamBagTotal or 0

	local registerEvent = self.RegisterEvent
	local registerMessage = self.RegisterMessage

	registerEvent(self, "PLAYER_MONEY")
	registerEvent(self, "GUILD_ROSTER_UPDATE", "UpdateGuildRoster")
	registerEvent(self, "PLAYER_GUILD_UPDATE", "UpdateGuildRoster")

	-- Track inventory changes for issue #458 - items like Imperial Silk
	registerEvent(self, "UNIT_INVENTORY_CHANGED", "HandleInventoryChanged")

	--crafting result, this is also when the reagents taken from the bank get saved
	if C_TradeSkillUI and C_TradeSkillUI.GetRecipeInfo then
		registerEvent(self, "TRADE_SKILL_ITEM_CRAFTED_RESULT", "HandleTradeSkillCraftResult")
	end

	registerEvent(self, "QUEST_ACCEPTED", "HandleQuestEvent")
	registerEvent(self, "QUEST_TURNED_IN", "HandleQuestEvent")

	registerEvent(self, "TRADE_SKILL_SHOW", "OnTradeSkillShow")
	registerEvent(self, "TRADE_SKILL_LIST_UPDATE", "OnTradeSkillListUpdate")
	-- Classic only - fires after TRADE_SKILL_SHOW when recipes are loaded
	if not C_TradeSkillUI or not C_TradeSkillUI.GetAllRecipeIDs then
		registerEvent(self, "TRADE_SKILL_UPDATE", "OnTradeSkillUpdate")
	end
	registerEvent(self, "TRADE_SKILL_DATA_SOURCE_CHANGED", "OnTradeSkillDataSourceChanged")
	--Classic Era and TBC Enchanting
	if _G.GetNumCrafts then
		registerEvent(self, "CRAFT_SHOW", "QueueCraftUpdate")
		registerEvent(self, "CRAFT_UPDATE", "QueueCraftUpdate")
	end

	registerEvent(self, "MAIL_INBOX_UPDATE")
	registerEvent(self, "MAIL_SEND_SUCCESS")
	GenericHook(self, "_sendMailHooked", nil, "SendMail", function(mailTo)
		ScannerSendMail(Scanner, mailTo, false)
	end)

	--auctions that expire or get cancelled go back to the mailbox, sold ones are removed
	registerEvent(self, "AUCTION_HOUSE_AUCTIONS_EXPIRED")
	registerEvent(self, "AUCTION_CANCELED")
	registerEvent(self, "AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION")

	registerEvent(self, "PLAYERBANKSLOTS_CHANGED")
	if BSYC.IsBankTabsActive then
		registerEvent(self, "BAG_CONTAINER_UPDATE", "QueueBankRescan")
		registerEvent(self, "BANK_TABS_CHANGED", "QueueBankRescan")
	end

	--register our custom Event Handlers
	registerMessage(self, "BAGSYNC_EVENT_MAILBOX")
	registerMessage(self, "BAGSYNC_EVENT_BANK")
	registerMessage(self, "BAGSYNC_EVENT_AUCTION")
	registerMessage(self, "BAGSYNC_EVENT_VOIDBANK")
	registerMessage(self, "BAGSYNC_EVENT_GUILDBANK")
	registerMessage(self, "BAGSYNC_EVENT_WARBANDBANK")

	--check to see if the ReagentBank is even enabled on server
	if IsReagentBankUnlocked then
		RegisterScannerEventHandler(self, "PLAYERREAGENTBANKSLOTS_CHANGED", "SaveReagents")
		RegisterScannerEventHandler(self, "REAGENTBANK_PURCHASED", "SaveReagents")
	else
		BSYC:SetModuleUnavailable("reagents")
		if BSYC.db and BSYC.db.player then BSYC.db.player.reagents = nil end
		Debug(BSYC_DL.WARN, "Module-Inactive", "reagents")
	end

	--check if voidbank is even enabled on server
	if CanUseVoidStorage and GetVoidItemInfo then
		RegisterScannerEventHandler(self, "VOID_TRANSFER_DONE", "SaveVoidBank")
	else
		BSYC:SetModuleUnavailable("void")
		if BSYC.db and BSYC.db.player then BSYC.db.player.void = nil end
		Debug(BSYC_DL.WARN, "Module-Inactive", "void")
	end

	--check to see if guildbanks are even enabled on server
	if CanGuildBankRepair then
		registerEvent(self, "GUILDBANKBAGSLOTS_CHANGED")
		registerEvent(self, "GUILDBANK_UPDATE_MONEY")
		registerEvent(self, "GUILDBANK_UPDATE_WITHDRAWMONEY")
	else
		BSYC:SetModuleUnavailable("guild")
		Debug(BSYC_DL.WARN, "Module-Inactive", "guild")
	end

	--check to see if warband banks are even enabled on server, the scanners check isWarbandActive themselves
	BSYC:RefreshWarbandState("login")
	if BSYC.hasWarbandAPI then
		registerEvent(self, "PLAYER_ACCOUNT_BANK_TAB_SLOTS_CHANGED")
		RegisterScannerEventHandler(self, "ACCOUNT_MONEY", "SaveWarbandBankMoney")
	else
		BSYC:SetModuleUnavailable("warband")
	end
	if not BSYC.isWarbandActive then
		Debug(BSYC_DL.WARN, "Module-Inactive", "warband")
	end

	--only do currency checks if the server even supports it
	if BSYC:CanDoCurrency() then
		registerEvent(self, "CURRENCY_DISPLAY_UPDATE")
		--check for the ability to do currency transfer
		local requestFunc = C_CurrencyInfo and C_CurrencyInfo.RequestCurrencyFromAccountCharacter
		if requestFunc then
			registerEvent(self, "CURRENCY_TRANSFER_LOG_UPDATE")
			GenericHook(self, "_currencyTransferHooked", C_CurrencyInfo, "RequestCurrencyFromAccountCharacter",
				function(sourceGUID, currencyID, transferAmt)
					--the cost is the total taken from the source character (amount + transfer fee)
					local transferCost = transferAmt or 0
					if type(C_CurrencyInfo.GetCostToTransferCurrency) == "function" then
						transferCost = C_CurrencyInfo.GetCostToTransferCurrency(currencyID, transferAmt) or transferCost
					end
					ScannerProcessCurrencyTransfer(Scanner, false, sourceGUID, currencyID, transferCost)
				end
			)
		end
	else
		BSYC:SetModuleUnavailable("currency")
		Debug(BSYC_DL.WARN, "Module-Inactive", "currency")
	end

	--Force guild roster update, so we can grab guild name.  Note this is nil on login, have to check for Classic and Retail though
	if C_GuildInfo and C_GuildInfo.GuildRoster then
		C_GuildInfo.GuildRoster() -- Retail
	elseif GuildRoster then
		GuildRoster() -- Classic
	end

	StartTimer(BSYC, "StartupScans", 2, Scanner, "StartupScans") --do the login player scans

	--BAG_UPDATE fires A LOT during login and when in between loading screens.  In general it's a very spammy event.
	--to combat this we are going to use the DELAYED event which fires after all the BAG_UPDATE are done.  Then go through the spam queue.
	registerEvent(self, "BAG_UPDATE")
	registerEvent(self, "BAG_UPDATE_DELAYED")

	registerEvent(self, "PLAYER_EQUIPMENT_CHANGED")
end

function Events:BAGSYNC_EVENT_MAILBOX(_, isOpen)
	Debug(BSYC_DL.DEBUG, "BAGSYNC_EVENT_MAILBOX", isOpen)
	if isOpen then
		ScannerSaveMailbox(Scanner, true)
	end
end

--scan on open and again on close, the bank isn't always loaded yet when it first opens (WoW Forever)
function Events:BAGSYNC_EVENT_BANK(_, isOpen)
	Debug(BSYC_DL.DEBUG, "BAGSYNC_EVENT_BANK", isOpen)
	StopTimer(BSYC, "BankRescan")
	ScannerSaveBank(Scanner)

	if isOpen then
		self:QueueWarbandScan()
	else
		--the bank flags drop right after this, so the closing scan can't wait on the timer
		StopTimer(BSYC, "WarbandScan")
		self:WarbandScan()
	end
end

--bank tab sockets (WoW Forever) and purchased tabs can change without a BAG_UPDATE for the container
function Events:QueueBankRescan()
	if Unit.atBank then
		StartTimer(BSYC, "BankRescan", 0.5, Scanner, "SaveBank")
	end
end

--the bank window and the warband banker can both report the warband bank opening, so only scan it once
function Events:QueueWarbandScan()
	if Unit.atBank or Unit.atWarbandBank then
		StartTimer(BSYC, "WarbandScan", 0.5, Events, "WarbandScan")
	end
end

function Events:WarbandScan()
	if not BSYC:RefreshWarbandState("bank") then return end
	ScannerSaveWarbandBank(Scanner)
	ScannerSaveWarbandBankMoney(Scanner)
end

function Events:BAGSYNC_EVENT_AUCTION(_, isOpen, isReady)
	Debug(BSYC_DL.DEBUG, "BAGSYNC_EVENT_AUCTION", isOpen, isReady)
	if isOpen and isReady then
		ScannerSaveAuctionHouse(Scanner)
	elseif isOpen and Unit.RequestOwnedAuctions then
		Unit:RequestOwnedAuctions()
	end
end

function Events:AUCTION_HOUSE_AUCTIONS_EXPIRED(_, auctionID)
	if not auctionID or not BSYC.tracking.auction then return end
	Scanner:RemoveAuction(auctionID, nil, true)
end

function Events:AUCTION_CANCELED(_, auctionID)
	if not auctionID or not BSYC.tracking.auction then return end
	Scanner:RemoveAuction(auctionID, nil, true)
end

function Events:AUCTION_HOUSE_SHOW_FORMATTED_NOTIFICATION(_, notification, itemName, auctionID)
	if not BSYC.tracking.auction or not notification then return end
	local AHNotify = Enum and Enum.AuctionHouseNotification
	if not AHNotify then return end

	--the old auction house doesn't send an auctionID, so fall back to the item name in the notification
	if notification == AHNotify.AuctionSold then
		Scanner:RemoveAuction(auctionID, not auctionID and itemName, false)
	elseif notification == AHNotify.AuctionExpired then
		Scanner:RemoveAuction(auctionID, not auctionID and itemName, true)
	end
end

function Events:BAGSYNC_EVENT_VOIDBANK(_, isOpen)
	Debug(BSYC_DL.DEBUG, "BAGSYNC_EVENT_VOIDBANK", isOpen)
	if isOpen then
		ScannerSaveVoidBank(Scanner)
	end
end

function Events:BAGSYNC_EVENT_GUILDBANK(_, isOpen)
	Debug(BSYC_DL.DEBUG, "BAGSYNC_EVENT_GUILDBANK", isOpen)
	if isOpen then
		self:GuildBank_Open()
	end
end

function Events:BAGSYNC_EVENT_WARBANDBANK(_, isOpen)
	Debug(BSYC_DL.DEBUG, "BAGSYNC_EVENT_WARBANDBANK", isOpen)
	if isOpen then
		self:QueueWarbandScan()
	end
end

function Events:MAIL_INBOX_UPDATE()
	StartTimer(BSYC, "MAIL_INBOX_UPDATE", 0.3, Scanner, "SaveMailbox")
end

function Events:MAIL_SEND_SUCCESS()
	ScannerSendMail(Scanner, nil, true)
end

function Events:PLAYERBANKSLOTS_CHANGED(_, slot)
	Debug(BSYC_DL.SL3, "PLAYERBANKSLOTS_CHANGED", slot, Unit.atBank, BSYC.IsBankTabsActive, BSYC.IsBankBagSlotsActive)
	--bank tabs have no root container, on Forever this fires when a bag is put in or taken out of a bank tab
	if BSYC.IsBankTabsActive then
		if Unit.atBank then
			self:QueueBankRescan()
		else
			--crafting with reagents from a bank tab, the slot is the tab number
			local tabIndex = BSYC.BankTabIndex
			local bagid = tabIndex and tonumber(slot) and (tabIndex.first + slot - 1)
			if bagid and bagid <= tabIndex.last then
				self:BAG_UPDATE(nil, bagid)
			end
		end
	else
		ScannerSaveBank(Scanner, true)
	end
end

function Events:PLAYER_ACCOUNT_BANK_TAB_SLOTS_CHANGED(_, slot)
	if Unit.atBank or Unit.atWarbandBank then
		self:QueueWarbandScan()
		return
	end
	--crafting with reagents from a warband tab, the slot is the tab number
	local bagid = BSYC.WarbandIndex and tonumber(slot) and BSYC.WarbandIndex.tabs[slot]
	if bagid then
		self:BAG_UPDATE(nil, bagid)
	end
end

function Events:GUILDBANKBAGSLOTS_CHANGED()
	StartTimer(BSYC, "GUILDBANKBAGSLOTS_CHANGED", 1, Events, "GuildBank_Changed")
end

function Events:GUILDBANK_UPDATE_MONEY()
	ScannerSaveGuildBankMoney(Scanner)
end

function Events:GUILDBANK_UPDATE_WITHDRAWMONEY()
	ScannerSaveGuildBankMoney(Scanner)
end

function Events:PLAYER_MONEY()
	local money = GetMoney and GetMoney() or 0
	local cursorMoney = GetCursorMoney and GetCursorMoney() or 0
	local tradeMoney = GetPlayerTradeMoney and GetPlayerTradeMoney() or 0
	if BSYC.db and BSYC.db.player then
		BSYC.db.player.money = money - cursorMoney - tradeMoney
	end
end

--swapping an equipment set fires this for every slot, so wait until they're done
function Events:PLAYER_EQUIPMENT_CHANGED()
	StartTimer(BSYC, "SaveEquipment", 0.2, Scanner, "SaveEquipment")
end

-- Track inventory changes for issue #458 - incremental updates only
function Events:HandleInventoryChanged(_, unit)
	if unit == "player" then
		Debug(BSYC_DL.SL3, "UNIT_INVENTORY_CHANGED", unit)
		QueueBagUpdates()
	end
end

-- Track quest-related item changes for issue #458 - incremental updates only
function Events:HandleQuestEvent(_, questID)
	Debug(BSYC_DL.SL3, "QUEST_EVENT", questID)
	QueueBagUpdates()
end

function Events:BAG_UPDATE(_, bagid)
	Debug(BSYC_DL.SL3, "BAG_UPDATE", bagid)
	if not bagid then return end

	--bank updates while the bank is closed only count if they came from crafting
	if BSYC.IsBankTabsActive and not Unit.atBank and not Unit.atWarbandBank
		and (IsBankContainer(bagid) or Scanner.IsWarbandBank(Scanner, bagid)) then
		if IsCraftingFromBank() then
			closedBankAllowed[bagid] = true
		else
			closedBankPending[bagid] = GetTime()
			return
		end
	end

	local queue = self.SpamBagQueue
	if not queue then
		queue = {}
		self.SpamBagQueue = queue
		self.SpamBagTotal = 0
	end

	if not queue[bagid] then
		queue[bagid] = true
		self.SpamBagTotal = (self.SpamBagTotal or 0) + 1
	end

	--this will act as a failsafe in case BAG_UPDATE_DELAYED doesn't get fired for some weird reason on a faulty server
	StartTimer(BSYC, "BagUpdateFailsafe", 3, Events, "BAG_UPDATE_DELAYED")
end

function Events:BAG_UPDATE_DELAYED()
	Debug(BSYC_DL.SL3, "BAG_UPDATE_DELAYED")
	local queue = self.SpamBagQueue
	if not queue then
		queue = {}
		self.SpamBagQueue = queue
	end
	if not self.SpamBagTotal then self.SpamBagTotal = 0 end

	Debug(BSYC_DL.INFO, "SpamBagQueue", self.SpamBagTotal)

	--stop failsafe timer
	StopTimer(BSYC, "BagUpdateFailsafe")

	if not next(queue) then
		self.SpamBagTotal = 0
		return
	end

	local totalProcessed = 0

	for bagid in pairs(queue) do
		Debug(BSYC_DL.SL1, "SpamBagCheck", bagid)
		if ProcessQueuedBag(bagid) then
			totalProcessed = totalProcessed + 1
		end

		queue[bagid] = nil
	end

	self.SpamBagTotal = 0

	Debug(BSYC_DL.INFO, "SpamBagQueue", "totalProcessed", totalProcessed)
end

function Events:UpdateGuildRoster()
	local player = UnitGetPlayerInfo(Unit, true)
	if not player then return end
	if BSYC.db and BSYC.db.player then
		BSYC.db.player.guild = player.guild
		BSYC.db.player.guildrealm = player.guildrealm
	end
end

function Events:GuildBank_Open()
	Debug(BSYC_DL.SL3, "GuildBank_Open", BSYC.tracking.guild)
	if not BSYC.tracking.guild then return end

	--I used to do one query per server response, but honestly it wasn't much of a difference then just spamming them all
	local numTabs = GetNumGuildBankTabs and GetNumGuildBankTabs() or 0
	if GetGuildBankTabInfo and QueryGuildBankTab then
		for tab = 1, numTabs do
			--permissions issue, only query tabs we can see duh (isViewable)
			if select(3, GetGuildBankTabInfo(tab)) then
				QueryGuildBankTab(tab)
			end
		end
	end
	self.queryGuild = true
end

function Events:GuildBank_Changed()
	Debug(BSYC_DL.SL3, "GuildBank_Changed", BSYC.tracking.guild)
	if not BSYC.tracking.guild then return end

	if not Unit.atGuildBank then
		if self.queryGuild then
			Print(BSYC, L.ScanGuildBankError)
			self.queryGuild = false
		end
		return
	end

	if self.queryGuild then
		self.queryGuild = false
		Print(BSYC, L.ScanGuildBankDone)
		--save all tabs
		ScannerSaveGuildBank(Scanner)
	else
		--save only current tab we are viewing or changed to
		local currentTab = GetCurrentGuildBankTab and GetCurrentGuildBankTab() or nil
		ScannerSaveGuildBank(Scanner, currentTab)
	end
end

function Events:CURRENCY_DISPLAY_UPDATE(_, currencyID, quantity)
	Debug(BSYC_DL.FINE, "CURRENCY_DISPLAY_UPDATE ENTRY - tracking.currency:", BSYC.tracking.currency, currencyID, quantity)

	if not BSYC.tracking.currency then
		Debug(BSYC_DL.FINE, "CURRENCY_DISPLAY_UPDATE EXIT - tracking.currency is false")
		return
	end

	--opening and closing the currency headers during our own scan can fire this again
	if Scanner.isScanningCurrency then return end

	--one currency changed that we already know about, no need for a full scan
	if currencyID and Scanner:UpdateCurrency(currencyID, quantity) then
		return
	end

	if Unit.InCombatLockdown(Unit) then
		Debug(BSYC_DL.FINE, "CURRENCY_DISPLAY_UPDATE - In combat, delaying until PLAYER_REGEN_ENABLED")
		if not self.doCurrencyUpdate then
			self.doCurrencyUpdate = true
			self:RegisterEvent("PLAYER_REGEN_ENABLED")
			Debug(BSYC_DL.FINE, "CURRENCY_DISPLAY_UPDATE - Registered PLAYER_REGEN_ENABLED")
		end
		return
	end

	--a fresh update from the server, so start the retries over
	Scanner.currencyRetries = nil
	StopTimer(BSYC, "SaveCurrency_Retry")
	StartTimer(BSYC, "CURRENCY_DISPLAY_UPDATE", 1, Scanner, "SaveCurrency", false)
end

function Events:PLAYER_REGEN_ENABLED()
	Debug(BSYC_DL.FINE, "PLAYER_REGEN_ENABLED ENTRY - doCurrencyUpdate:", self.doCurrencyUpdate)


	self:UnregisterEvent("PLAYER_REGEN_ENABLED")
	self.doCurrencyUpdate = nil
	Debug(BSYC_DL.FINE, "PLAYER_REGEN_ENABLED - Unregistered PLAYER_REGEN_ENABLED, cleared doCurrencyUpdate flag")

	StartTimer(BSYC, "CURRENCY_DISPLAY_UPDATE", 1, Scanner, "SaveCurrency", false)
end

-- Modern Retail (Dragonflight+) crafting event - ONLY fires for actual crafts
function Events:HandleTradeSkillCraftResult()
	Debug(BSYC_DL.SL1, "TRADE_SKILL_ITEM_CRAFTED_RESULT", "Crafting complete - queueing bag update")
	craftTime = GetTime()

	--the bank updates for the reagents can show up just before the craft result does
	for bagid, seen in pairs(closedBankPending) do
		closedBankPending[bagid] = nil
		if (craftTime - seen) <= CRAFT_BANK_WINDOW then
			self:BAG_UPDATE(nil, bagid)
		end
	end

	QueueBagUpdates()
end

function Events:OnTradeSkillShow()
	Debug(BSYC_DL.SL3, "TRADE_SKILL_SHOW: Fired, queueing scan")
	self._TradeSkillEvent = true
	self:QueueProfessionUpdate()
end

function Events:OnTradeSkillListUpdate()
	-- Only queue if this is following a TRADE_SKILL_SHOW event
	if self._TradeSkillEvent then
		self._TradeSkillEvent = nil
		self:QueueProfessionUpdate()
	end
end

function Events:OnTradeSkillUpdate()
	-- Classic only event - fires after TRADE_SKILL_SHOW when recipes are loaded
	Debug(BSYC_DL.SL3, "TRADE_SKILL_UPDATE: Fired, queuing profession scan")
	self:QueueProfessionUpdate()
end

function Events:OnTradeSkillDataSourceChanged()
	--this gets fired when they switch professions while still having the tradeskill window open
	if not self._TradeSkillEvent then
		self._TradeSkillEvent = true
		self:QueueProfessionUpdate()
	end
end

function Events:CURRENCY_TRANSFER_LOG_UPDATE()
	ScannerProcessCurrencyTransfer(Scanner, true)
	Scanner.currencyTransferInProgress = false
end
