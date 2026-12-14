--[[
  MIT License

  Copyright (c) 2019 Michael Wiesendanger

  Permission is hereby granted, free of charge, to any person obtaining
  a copy of this software and associated documentation files (the
  "Software"), to deal in the Software without restriction, including
  without limitation the rights to use, copy, modify, merge, publish,
  distribute, sublicense, and/or sell copies of the Software, and to
  permit persons to whom the Software is furnished to do so, subject to
  the following conditions:

  The above copyright notice and this permission notice shall be
  included in all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
  EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
  MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
  NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
  LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
  OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
  WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
]]--

gm = gm or {}
local me = gm

me.tag = "Core"

--[[
  Addon load
]]--
function me.OnLoad()
  me.logger.InitializeLogging()
  me.RegisterEvents()
  me.cmd.SetupSlashCmdList()
end

--[[
  Register addon events
]]--
function me.RegisterEvents()
  -- register to player login event also fires on /reload
  this:RegisterEvent("PLAYER_LOGIN")
  -- register to inventory changed - fires for each change in the inventory
  if this.RegisterUnitEvent then
    this:RegisterUnitEvent("UNIT_INVENTORY_CHANGED", "player")
  else
    this:RegisterEvent("UNIT_INVENTORY_CHANGED")
  end
  -- fires when the cooldown for an action bar item begins or ends
  this:RegisterEvent("ACTIONBAR_UPDATE_COOLDOWN")
  -- fires when the player leaves combat status
  this:RegisterEvent("PLAYER_REGEN_ENABLED")
  -- fires when a player resurrects after being in spirit form
  this:RegisterEvent("PLAYER_UNGHOST")
  -- fires when the player's spirit is released after death or when the player accepts a resurrection without releasing
  this:RegisterEvent("PLAYER_ALIVE")
  -- fired when the keybindings are changed
  this:RegisterEvent("UPDATE_BINDINGS")

  --[[
    Optional ClassicAPI events. They do not exist on a stock 1.12 client and simply never
    fire there, so the addon keeps working without ClassicAPI. pcall guards against clients
    that reject unknown event names.
      PLAYER_EQUIPMENT_CHANGED (equipmentSlot, hasCurrent)
      BAG_UPDATE_DELAYED (no arguments)
  ]]--
  pcall(this.RegisterEvent, this, "PLAYER_EQUIPMENT_CHANGED")
  pcall(this.RegisterEvent, this, "BAG_UPDATE_DELAYED")
  pcall(this.RegisterEvent, this, "GET_ITEM_INFO_RECEIVED")
end

--[[
  MainFrame OnEvent handler
]]--
function me.OnEvent()
  if event == "PLAYER_LOGIN" then
    me.logger.LogEvent(me.tag, "PLAYER_LOGIN")
    me.hasClassicAPI = (CLASSIC_API_VERSION ~= nil)
    me.hasNampower = (type(GetNampowerVersion) == "function")
    -- Always register BAG_UPDATE (debounced by 50ms) so stock 1.12.1 and older
    -- ClassicAPI builds without BAG_UPDATE_DELAYED still refresh open menus.
    this:RegisterEvent("BAG_UPDATE")
    if me.hasNampower then
      this:RegisterEvent("SPELL_CAST_EVENT")
    end
    me.Initialize()
  elseif event == "UPDATE_BINDINGS" then
    me.gui.ShowKeyBindings()
  elseif event == "ACTIONBAR_UPDATE_COOLDOWN" then
    me.logger.LogEvent(me.tag, "ACTIONBAR_UPDATE_COOLDOWN")
    -- only does work while the main frame is visible
    me.cooldown.CooldownUpdate()
  elseif event == "UNIT_INVENTORY_CHANGED" and arg1 == "player" then
    me.logger.LogEvent(me.tag, "UNIT_INVENTORY_CHANGED")
    me.ScheduleInventoryRefresh()
  elseif event == "PLAYER_EQUIPMENT_CHANGED" then
    me.logger.LogEvent(me.tag, "PLAYER_EQUIPMENT_CHANGED")
    me.ScheduleInventoryRefresh()
  elseif event == "BAG_UPDATE_DELAYED" or event == "BAG_UPDATE" then
    me.logger.LogEvent(me.tag, event)
    me.ScheduleInventoryRefresh()
  elseif event == "GET_ITEM_INFO_RECEIVED" then
    local slotFrame = getglobal(GM_CONSTANTS.ELEMENT_SLOT_FRAME)
    if slotFrame and slotFrame:IsVisible() then
      me.ScheduleInventoryRefresh()
    end
  elseif event == "SPELL_CAST_EVENT" then
    -- Nampower: arg1=success (1), arg5=itemId (0 if not an item cast)
    if arg1 == 1 and arg5 and arg5 ~= 0 then
      local itemIdStr = tostring(arg5)
      local items = me.itemManager.GetAllRegisteredItems()
      for _, item in pairs(items) do
        if not item.gmSlotDisabled and me.itemHelper.GetItemIdBySlot(item.slotId) == itemIdStr then
          me.logger.LogEvent(me.tag, "SPELL_CAST_EVENT item=" .. itemIdStr .. " slot=" .. item.slotId)
          me.quickChange.CheckItemUse(item.slotId)
          me.gui.ReflectItemUse(item.gmSlotPosition)
          break
        end
      end
    end
  elseif (event == "PLAYER_REGEN_ENABLED" or event == "PLAYER_UNGHOST"
    or event == "PLAYER_ALIVE") and not me.common.IsPlayerReallyDead() then
      if event == "PLAYER_REGEN_ENABLED" then
        me.logger.LogEvent(me.tag, "PLAYER_REGEN_ENABLED")
      elseif event == "PLAYER_UNGHOST" then
        me.logger.LogEvent(me.tag, "PLAYER_UNGHOST")
      elseif event == "PLAYER_ALIVE" then
        me.logger.LogEvent(me.tag, "PLAYER_ALIVE")
      end
      -- player is alive again or left combat - work through all combat queues
      me.combatQueue.ProcessQueue()
  end
end

--[[
  Init function
]]--
function me.Initialize()
  --setup random seed
  math.randomseed(GetTime())
  me.logger.LogDebug(me.tag, "Initialize addon")

  me.addonOptions.SetupConfiguration()
  -- create and start timers
  me.SetupTimers()
  -- register all items
  me.RegisterItems()
  -- update all registered worn items
  me.itemManager.UpdateWornItems()
  -- show keybindings for all registered items
  me.gui.ShowKeyBindings()
  -- load slot positions from configuration
  me.gui.LoadSlotPositions()
  me.opt.ReflectLockState(me.addonOptions.IsWindowLocked())
  -- apply scale and keep the window on screen
  me.extras.ApplyWindowSettings()

  -- show welcome message
  DEFAULT_CHAT_FRAME:AddMessage(
    string.format(GM_ENVIRONMENT.ADDON_NAME .. gm.L["help"], GM_ENVIRONMENT.ADDON_VERSION))
end

--[[
  Setup timer functions
]]--
function me.SetupTimers()
  me.timer.CreateTimer("MenuMouseover", me.gui.SlotFrameMouseOver, .25, true)
  me.timer.CreateTimer("CooldownUpdate", me.cooldown.CooldownUpdate, 1, true)
  -- one-shot debounce timer that coalesces bursts of inventory/bag events into one refresh
  me.timer.CreateTimer("InventoryRefresh", me.RefreshInventory, 0.05, false)

  me.timer.StartTimer("CooldownUpdate")
end

--[[
  Request a refresh of the worn items (and the open bagged items menu). Calling this
  repeatedly within 50ms results in a single refresh.
]]--
function me.ScheduleInventoryRefresh()
  me.timer.StartTimer("InventoryRefresh")
end

--[[
  Refresh all worn items and rebuild the bagged items menu if it is currently open
]]--
function me.RefreshInventory()
  me.logger.LogDebug(me.tag, "Refresh inventory")
  -- update all registered worn items
  me.itemManager.UpdateWornItems()

  if getglobal(GM_CONSTANTS.ELEMENT_SLOT_FRAME):IsVisible() then
    -- rebuild possible changed menu
    me.gui.BuildMenu()
  end
end

--[[
  Register items with the itemmanager module
]]--
function me.RegisterItems()
  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.HEAD.name,
    GM_CONSTANTS.ITEMS.HEAD.localizationKey,
    GM_CONSTANTS.ITEMS.HEAD.slotId,
    1,
    false
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.NECK.name,
    GM_CONSTANTS.ITEMS.NECK.localizationKey,
    GM_CONSTANTS.ITEMS.NECK.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.SHOULDER.name,
    GM_CONSTANTS.ITEMS.SHOULDER.localizationKey,
    GM_CONSTANTS.ITEMS.SHOULDER.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.CLOAK.name,
    GM_CONSTANTS.ITEMS.CLOAK.localizationKey,
    GM_CONSTANTS.ITEMS.CLOAK.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.CHEST.name,
    GM_CONSTANTS.ITEMS.CHEST.localizationKey,
    GM_CONSTANTS.ITEMS.CHEST.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.WAIST.name,
    GM_CONSTANTS.ITEMS.WAIST.localizationKey,
    GM_CONSTANTS.ITEMS.WAIST.slotId,
    2,
    false
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.LEGS.name,
    GM_CONSTANTS.ITEMS.LEGS.localizationKey,
    GM_CONSTANTS.ITEMS.LEGS.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.FEET.name,
    GM_CONSTANTS.ITEMS.FEET.localizationKey,
    GM_CONSTANTS.ITEMS.FEET.slotId,
    3,
    false
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.WRIST.name,
    GM_CONSTANTS.ITEMS.WRIST.localizationKey,
    GM_CONSTANTS.ITEMS.WRIST.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.HANDS.name,
    GM_CONSTANTS.ITEMS.HANDS.localizationKey,
    GM_CONSTANTS.ITEMS.HANDS.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.UPPER_FINGER.name,
    GM_CONSTANTS.ITEMS.UPPER_FINGER.localizationKey,
    GM_CONSTANTS.ITEMS.UPPER_FINGER.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.LOWER_FINGER.name,
    GM_CONSTANTS.ITEMS.LOWER_FINGER.localizationKey,
    GM_CONSTANTS.ITEMS.LOWER_FINGER.slotId,
    nil,
    true
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.UPPER_TRINKET.name,
    GM_CONSTANTS.ITEMS.UPPER_TRINKET.localizationKey,
    GM_CONSTANTS.ITEMS.UPPER_TRINKET.slotId,
    4,
    false
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.LOWER_TRINKET.name,
    GM_CONSTANTS.ITEMS.LOWER_TRINKET.localizationKey,
    GM_CONSTANTS.ITEMS.LOWER_TRINKET.slotId,
    5,
    false
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.MAINHAND.name,
    GM_CONSTANTS.ITEMS.MAINHAND.localizationKey,
    GM_CONSTANTS.ITEMS.MAINHAND.slotId,
    6,
    false
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.OFFHAND.name,
    GM_CONSTANTS.ITEMS.OFFHAND.localizationKey,
    GM_CONSTANTS.ITEMS.OFFHAND.slotId,
    7,
    false
  )

  me.itemManager.RegisterItem(
    GM_CONSTANTS.ITEMS.RANGED.name,
    GM_CONSTANTS.ITEMS.RANGED.localizationKey,
    GM_CONSTANTS.ITEMS.RANGED.slotId,
    nil,
    true
  )
end
