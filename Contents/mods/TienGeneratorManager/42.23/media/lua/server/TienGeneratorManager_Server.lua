--[[
    Tien's Generator Manager -- server: bills fuel, cuts and restores power, takes the map's
    requests. Runs on a dedicated server, on the host of a hosted game and in single player.

    Unpowered squares are an emulated power cut (a square cannot really lose power, see the
    shared file):
    - Devices with a switch that are on get switched off and remembered (modData WAS_ON), and
      anything switched on there is switched off again within a second. Once the square has
      power again (or no running generator reaches it any more, or CutPower is turned off)
      they are switched back on: the same as power coming back. All calls are server ones
      that sync themselves: IsoLightSwitch.setActive (switchLight + syncIsoObject, plus the
      room's lightsActive through GameServer.sendMetaGrid), IsoStove.setActivated + sync(),
      washers/dryers setActivated + sendObjectChange(WASHER_STATE / DRYER_STATE) as
      ISToggleClothingWasher does, IsoCarBatteryCharger.setActivated + sync() as
      ISActivateCarBatteryChargerAction does, DeviceData.setIsTurnedOn (transmits itself).
    - Ceiling lights switch their whole room (IsoLightSwitch.switchLight sets every switch of
      the room), so a room is cut only when none of its switches is on a powered square.
    - Fridges and freezers are unplugged with vanilla's plug (42.23, traced in 42.23.0-RC4,
      2026-12-11): IsoObject.setIsUnplugged(b), what the Plug In / Unplug menu
      (ISPlugUnplugAction:complete, server) calls. The flag is saved (IsoObject.save, bit
      16384) and synced by its own sync() (syncIsoObjectSend carries it for any canUnplug
      object = fridge or freezer container; clients fire OnContainerUpdate). With it,
      checkObjectPowered() is false (so ItemContainer.isPowered, getTemperature 1.0, no
      freezing), Food.updateAge skips the fridge factor (~768), and
      getGeneratorPowerConsumption() is 0: the same as a fridge without power, while the
      containers stay fridges for the loot window ("Unplugged" in its title) and other mods.
      Only fridges this mod unplugged carry the mark (modData UNPLUGGED) and are plugged back;
      a player's own Unplug is left alone, and a player plugging in a fridge on a cut square
      gets it unplugged again within a second, like any device switched on there.
      The 42.22 version unplugged by ItemContainer.setType("tgm_fridge" / "tgm_freezer") with
      the original types in modData TYPES; such a fridge gets its types back as soon as its
      square is seen (and the real plug if it is still cut).

    Squares with a mark are kept in TGM.marked (and found again by LoadGridsquare after a
    restart or when their chunk loads), so a device is never left cut once its square has
    power again.

    Fuel: TGM.recompute bills every device square to the generator powering it and TGM.reassert
    puts that back on each generator every tick (only the server drains:
    IsoGenerator.update returns early on clients). A generator first updated after its
    chunk loads drains the hours it missed at once, at the engine's own geometric value; a
    couple of seconds later settleReturn sets its fuel to what the mod's billing leaves
    (and stops it if that ran out, or starts it again if only the engine's rate did).

    Unloaded generators (see the shared file): the engine keeps powering their squares, so
    the registry keeps each one's last known state and the passes treat it as running with
    those settings until its fuel would have run out, then cut what it still powers.
--]]

require "TienGeneratorManager"

if isClient() then return end

local TGM = TienGeneratorManager

TGM.marked = TGM.marked or {}

-- ---- switching -----------------------------------------------------------------------

local function sendWasherDryer(obj, washer, dryer)
    if washer then obj:sendObjectChange(IsoObjectChange.WASHER_STATE) end
    if dryer then obj:sendObjectChange(IsoObjectChange.DRYER_STATE) end
end

-- Switches a device off; returns what to give back later (true, or "w"/"d"/"wd" for a
-- stacked washer and dryer).
local function switchOff(obj)
    if instanceof(obj, "IsoLightSwitch") then
        obj:setActive(false, false, true)
        return true
    elseif instanceof(obj, "IsoStove") then
        obj:setActivated(false)
        obj:sync()
        return true
    elseif instanceof(obj, "IsoTelevision") or instanceof(obj, "IsoRadio") then
        obj:getDeviceData():setIsTurnedOn(false)
        return true
    elseif instanceof(obj, "IsoStackedWasherDryer") then
        local washer, dryer = obj:isWasherActivated(), obj:isDryerActivated()
        obj:setWasherActivated(false)
        obj:setDryerActivated(false)
        sendWasherDryer(obj, washer, dryer)
        return (washer and "w" or "") .. (dryer and "d" or "")
    elseif instanceof(obj, "IsoCombinationWasherDryer") then
        obj:setActivated(false)
        sendWasherDryer(obj, obj:isModeWasher(), not obj:isModeWasher())
        return true
    elseif instanceof(obj, "IsoClothingWasher") then
        obj:setActivated(false)
        sendWasherDryer(obj, true, false)
        return true
    elseif instanceof(obj, "IsoClothingDryer") then
        obj:setActivated(false)
        sendWasherDryer(obj, false, true)
        return true
    elseif instanceof(obj, "IsoCarBatteryCharger") then
        obj:setActivated(false)
        obj:sync()
        return true
    end
    return nil
end

local function switchOn(obj, was)
    if instanceof(obj, "IsoLightSwitch") then
        obj:setActive(true, false, true)
    elseif instanceof(obj, "IsoStove") then
        obj:setActivated(true)
        obj:sync()
    elseif instanceof(obj, "IsoTelevision") or instanceof(obj, "IsoRadio") then
        obj:getDeviceData():setIsTurnedOn(true)
    elseif instanceof(obj, "IsoStackedWasherDryer") then
        local washer = type(was) == "string" and string.find(was, "w", 1, true) ~= nil
        local dryer = type(was) == "string" and string.find(was, "d", 1, true) ~= nil
        if washer then obj:setWasherActivated(true) end
        if dryer then obj:setDryerActivated(true) end
        sendWasherDryer(obj, washer, dryer)
    elseif instanceof(obj, "IsoCombinationWasherDryer") then
        obj:setActivated(true)
        sendWasherDryer(obj, obj:isModeWasher(), not obj:isModeWasher())
    elseif instanceof(obj, "IsoClothingWasher") then
        obj:setActivated(true)
        sendWasherDryer(obj, true, false)
    elseif instanceof(obj, "IsoClothingDryer") then
        obj:setActivated(true)
        sendWasherDryer(obj, false, true)
    elseif instanceof(obj, "IsoCarBatteryCharger") then
        obj:setActivated(true)
        obj:sync()
    end
end

-- A fridge the 42.22 version unplugged: its original container types back.
local function restoreOldTypes(obj)
    local md = obj:getModData()
    local types = md[TGM.TYPES]
    if type(types) == "table" then
        for index, original in pairs(types) do
            local container = obj:getContainerByIndex(index - 1)
            if container and TGM.PLUGGED_TYPE[container:getType()] == original then
                container:setType(original)
            end
        end
    end
    md[TGM.TYPES] = nil
    obj:sendObjectChange(IsoObjectChange.CONTAINERS)
    obj:transmitModData()
end

-- Returns true when it unplugged the fridge (false: it already was).
local function unplug(obj)
    if TGM.hasOldTypes(obj) then restoreOldTypes(obj) end
    if obj:isUnplugged() then return false end
    obj:setIsUnplugged(true)
    obj:getModData()[TGM.UNPLUGGED] = true
    obj:transmitModData()
    return true
end

local function plugIn(obj)
    if TGM.hasOldTypes(obj) then restoreOldTypes(obj) end
    local md = obj:getModData()
    if md[TGM.UNPLUGGED] then
        md[TGM.UNPLUGGED] = nil
        if obj:isUnplugged() then obj:setIsUnplugged(false) end
        obj:transmitModData()
    end
end

-- ---- cutting and restoring -----------------------------------------------------------

local function markSquare(square)
    local x, y, z = square:getX(), square:getY(), square:getZ()
    TGM.marked[TGM.key(x, y, z)] = { x = x, y = y, z = z }
end

local function remember(obj, was)
    local md = obj:getModData()
    if md[TGM.WAS_ON] == nil and was ~= nil and was ~= "" then
        md[TGM.WAS_ON] = was
    end
end

-- A square with devices every running generator that reaches them has red: keep those
-- without power (decided per device: light switches reach further, TGM.resolveDevice).
-- Returns true when it switched something off.
local function cutSquare(square)
    local changed = false
    local devices = TGM.devicesOn(square)
    for i = 1, #devices do
        local obj = devices[i]
        if TGM.resolveDevice(obj, square) ~= TGM.OFF then
            -- powered (or left to vanilla): nothing to cut
        elseif TGM.isFridge(obj) then
            if TGM.unplugsFridges() and (TGM.hasOldTypes(obj) or not obj:isUnplugged()) and unplug(obj) then
                markSquare(square)
                changed = true
            end
        elseif TGM.isRoomLight(obj) then
            if not TGM.state.roomPowered[square:getRoom()] and obj:isActivated() then
                remember(obj, switchOff(obj))
                markSquare(square)
                changed = true
            end
        elseif TGM.isOn(obj) == true then
            remember(obj, switchOff(obj))
            markSquare(square)
            changed = true
        end
    end
    return changed
end

-- A square with cut devices: give them back once it has power (or is left to vanilla).
local function restoreSquare(square, key)
    local left = false
    local changed = false
    local devices = TGM.devicesOn(square)
    for i = 1, #devices do
        local obj = devices[i]
        local stillCut = TGM.resolveDevice(obj, square) == TGM.OFF
        if TGM.isUnplugged(obj) then
            if stillCut and TGM.unplugsFridges() then
                -- a 42.22 type swap becomes the real plug here
                if TGM.hasOldTypes(obj) and unplug(obj) then changed = true end
                left = true
            else
                plugIn(obj)
                changed = true
            end
        end
        local was = obj:hasModData() and obj:getModData()[TGM.WAS_ON]
        if was then
            local keepCut = stillCut
            if TGM.isRoomLight(obj) then
                keepCut = stillCut and not TGM.state.roomPowered[square:getRoom()]
            end
            if keepCut then
                left = true
            else
                obj:getModData()[TGM.WAS_ON] = nil
                switchOn(obj, was)
                changed = true
            end
        end
    end
    if not left then TGM.marked[key] = nil end
    return changed
end

local function restoreAll()
    local changed = false
    for key, s in pairs(TGM.marked) do
        local square = getSquare(s.x, s.y, s.z)
        if square and restoreSquare(square, key) then changed = true end
    end
    return changed
end

local function cutAll()
    local changed = false
    for _, s in pairs(TGM.state.cut) do
        local square = getSquare(s.x, s.y, s.z)
        if square and cutSquare(square) then changed = true end
    end
    return changed
end

-- Recompute when something changed, give back what has power again, cut what has none.
-- Switching changes what is drawn, so a pass that switched anything bills again in the next
-- one (a second later).
--
-- The recompute walks every square of every running generator's reach (~11,600 each at range
-- 20, 3 floors up and down) and ran once a game minute and after every change, in one go: a
-- server tick stalled for it, and in single player (same thread as the frame) the game
-- hitched every game minute. It runs as a job now (TGM.Jobs, a few ms a tick): the previous
-- TGM.state stays in use until the new one is complete, restoring follows in the same job
-- once it is, and a request made meanwhile (dirty, or force from a map change) starts another
-- pass when this one ends. Cutting keeps running every second from the latest state.
local PASS_JOB = "TienGeneratorManager.pass"

local function passJob()
    TGM.recompute(not isServer())
    if restoreAll() then TGM.dirty = true end
    if TGM.cutsPower() and cutAll() then TGM.dirty = true end
end

function TGM.serverPass(force)
    if force then TGM.dirty = true end
    if TGM.dirty and not TGM.Jobs.IsRunning(PASS_JOB) then
        TGM.Jobs.Start(PASS_JOB, passJob)
    end
    if not TGM.Jobs.IsRunning(PASS_JOB) and TGM.cutsPower() and cutAll() then TGM.dirty = true end
end

-- ---- loop ----------------------------------------------------------------------------

local lastSecond = 0
local lastActive = {}
local failed = false

-- A generator loaded again after being away: the engine has drained the missed hours at its
-- own geometric rate (or stopped it when that ran it dry). Its fuel is set to what the mod's
-- billing leaves instead; out of fuel by that = stopped, as it would have been; stopped by
-- the engine's rate alone (fuel 0, not broken) while the billing leaves fuel = running again.
local function settleReturn(e, gen)
    local left = e.active == true and TGM.fuelLeft(e)
    if not left then return end
    local fuel = math.min(math.max(left, 0), 10)
    if gen:isActivated() then
        if left <= 0 then
            gen:setFuel(0)
            gen:setActivated(false)
            TGM.log(string.format("the generator at %s ran out of fuel while unloaded", e.key))
        elseif math.abs(gen:getFuel() - fuel) > 0.0001 then
            gen:setFuel(fuel)
        end
    elseif left > 0 and gen:getFuel() <= 0 and gen:getCondition() > 0 then
        gen:setFuel(fuel)
        gen:setActivated(true)
    end
    TGM.dirty = true
end

-- The engine's own catch-up runs in the generator's first update after its chunk loads, so
-- the fuel is settled once it has been loaded for SETTLE_SECONDS; until then its record from
-- before it went away is kept.
local SETTLE_SECONDS = 2

local function everySecond()
    for key, e in pairs(TGM.generators) do
        local gen = TGM.liveGenerator(e)
        if gen then
            if e.away then
                e.settle = (tonumber(e.settle) or 0) + 1
                if e.settle >= SETTLE_SECONDS then
                    settleReturn(e, gen)
                    e.away, e.settle = nil, nil
                end
            end
            if not e.away then TGM.noteLive(e, gen) end
        elseif e.hour then
            e.away, e.settle = true, nil
        end
        local active = gen ~= nil and gen:isActivated()
        if lastActive[key] ~= active then
            lastActive[key] = active
            TGM.dirty = true
        end
    end
    TGM.serverPass(false)
end

-- One registry per world, kept in its global mod data (entries keep each generator's last
-- known state, see the shared file). In single player Lua is not always reloaded between
-- games, so everything per world starts again here.
local function onInitGlobalModData()
    local store = ModData.getOrCreate(TGM.STORE)
    for key, e in pairs(store) do
        if type(e) ~= "table" or not (tonumber(e.x) and tonumber(e.y) and tonumber(e.z)) then
            store[key] = nil
        else
            e.key = key
        end
    end
    TGM.generators = store
    TGM.marked = {}
    TGM.state = { byGen = {}, cut = {}, roomPowered = {}, roomCut = {} }
    TGM.dirty = true
    lastActive = {}
end

Events.OnInitGlobalModData.Add(onInitGlobalModData)

local function onTick()
    if failed then return end
    local ok, err = pcall(function()
        TGM.reassert()
        local now = getTimestampMs()
        if now - lastSecond >= 1000 then
            lastSecond = now
            everySecond()
        end
    end)
    if not ok then
        failed = true
        TGM.log("stopped after an error: " .. tostring(err))
    end
end

local function onEveryOneMinute()
    -- new or moved devices, changed sandbox options
    TGM.dirty = true
end

-- Marked devices are found again when their chunk loads (after a restart, or when a player
-- comes back), so they are given back or kept cut by the next pass.
function TGM.onSquareLoaded(square)
    local objects = square:getObjects()
    for i = 0, objects:size() - 1 do
        local obj = objects:get(i)
        if obj:hasModData() then
            local md = obj:getModData()
            if md[TGM.WAS_ON] ~= nil or md[TGM.TYPES] ~= nil or md[TGM.UNPLUGGED] ~= nil then
                markSquare(square)
                TGM.dirty = true
                return
            end
        end
    end
end

-- ---- requests ------------------------------------------------------------------------

local MAX_KEYS = 5000

-- Returns true, or false and a reason (an IG_UI key).
function TGM.applySet(player, args)
    local gx, gy, gz = tonumber(args.gx), tonumber(args.gy), tonumber(args.gz)
    local state = args.state
    local all = args.all == true
    local floor = tonumber(args.floor)
    if not (gx and gy and gz) or (not all and type(args.keys) ~= "table") or (all and not floor)
            or (state ~= TGM.GREEN and state ~= TGM.RED and state ~= TGM.AUTO) then
        return false, "IGUI_TGM_Refused"
    end
    local gen = TGM.generatorAt(gx, gy, gz)
    if not gen then return false, "IGUI_TGM_RefusedNoGenerator" end
    local g = TGM.refreshGeom()
    if player then
        if math.abs(player:getX() - gx) > g.radius + 5 or math.abs(player:getY() - gy) > g.radius + 5 then
            return false, "IGUI_TGM_RefusedTooFar"
        end
        if not SafeHouse.isSafehouseAllowInteract(gen:getSquare(), player) then
            return false, "IGUI_TGM_RefusedSafehouse"
        end
    end
    local md = gen:getModData()
    local settings = md[TGM.SETTINGS]
    if type(settings) ~= "table" then settings = {} end
    local count = 0
    if all then
        -- every square of one floor in reach: that floor's default, its squares' own settings cleared
        if floor < math.max(-32, gz - g.vr) or floor > math.min(31, gz + g.vr + 1) then
            return false, "IGUI_TGM_Refused"
        end
        local kept = {}
        for key, value in pairs(settings) do
            local _, _, z = TGM.parseKey(key)
            if z ~= floor and key ~= TGM.floorKey(floor) then kept[key] = value end
        end
        settings = kept
        if state ~= TGM.AUTO then settings[TGM.floorKey(floor)] = state end
        count = -1
    else
        for _, key in pairs(args.keys) do
            count = count + 1
            if count > MAX_KEYS then break end
            local x, y, z = TGM.parseKey(key)
            -- in reach, or within one tile of it (lights, see TGM.reachesAround)
            if x and TGM.nearRange(g, gx, gy, gz, x, y, z) then
                -- auto against a floor default of connect / disconnect has to be stored, or
                -- the square would fall back to that default; otherwise auto = no entry
                local floorDefault = settings[TGM.floorKey(z)]
                if state == TGM.AUTO and floorDefault ~= TGM.GREEN and floorDefault ~= TGM.RED then
                    settings[key] = nil
                else
                    settings[key] = state
                end
            end
        end
    end
    md[TGM.SETTINGS] = settings
    gen:transmitModData()
    TGM.register(gx, gy, gz)
    TGM.serverPass(true)
    if player and isServer() then
        TGM.log(string.format("%s set %s of the generator at %d,%d,%d to %s", player:getUsername(),
            all and string.format("every square of floor %d", floor) or string.format("%d squares", count),
            gx, gy, gz, state))
    end
    return true
end

local function onClientCommand(module, command, player, args)
    if module ~= TGM.MODULE then return end
    args = args or {}
    if command == "set" then
        local ok, reason = TGM.applySet(player, args)
        local reply = { gx = args.gx, gy = args.gy, gz = args.gz, reason = reason }
        if ok then
            sendServerCommand(TGM.MODULE, "applied", reply)
        else
            sendServerCommand(player, TGM.MODULE, "refused", reply)
        end
    elseif command == "register" then
        local gx, gy, gz = tonumber(args.gx), tonumber(args.gy), tonumber(args.gz)
        if gx and gy and gz and TGM.generatorAt(gx, gy, gz) then
            TGM.register(gx, gy, gz)
        end
    end
end

Events.OnTick.Add(onTick)
Events.EveryOneMinute.Add(onEveryOneMinute)
Events.OnClientCommand.Add(onClientCommand)
