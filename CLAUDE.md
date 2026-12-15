# Tien's Generator Manager — working notes

Wire generators to devices per square. Each generator has a top-down map of its reach (right-click a generator >
Generator > Manage Power); each square is green (connected), red (not connected) or yellow (auto, the default, not
stored). A square is powered by the closest running generator in reach that has it green, else the closest running one
that has it yellow; if every running generator in reach has it red it is unpowered; squares no running generator
reaches are left to vanilla. Ties by coordinates. Replaces Nick's Generator Manager (workshop 3794099205,
`incompatible=\NicksGeneratorManager`): both would fight over `setTotalPowerUsing`.

Engine facts below were traced in the 42.21 jar (Vineflower). Decompiles and tools: the modding hub `D:\Zomboid`
(its README.md; `D:\Zomboid\<version>\src`). Line numbers are approximate and shift between builds.

## Version folders (2026-12-11)

`42` (runs on 42.22) and `42.23` (a full copy; the game loads the highest folder <= its version, folders never
merge). 42.23 is stable since 2026-12-14: `42` is frozen and all work goes into `42.23` only (user, 2026-12-15). The only
difference so far is how fridges are unplugged (below, "Fridges on 42.23").

## Files

- `media/lua/shared/TienGeneratorManager.lua`: settings in the generator's modData (`TGM = { ["x,y,z"] = "g" | "r" }`),
  generator registry (coords only), `resolve(x, y, z)`, device helpers, `recompute` (one pass over every running
  generator's reach: billing per generator, cut squares, rooms), `reassert` (every tick), requests.
- `media/lua/server/TienGeneratorManager_Server.lua` (`if isClient() then return end`): power cuts and give-backs,
  fridge unplugging, the per-second pass, `set` / `register` commands. The recompute + restore run as a job
  (`TGM.serverPass` → `TGM.Jobs.Start("TienGeneratorManager.pass")`, 8 ms a tick on a server, 3 ms in single player
  where it shares the frame): done in one go it stalled a server tick, and in single player hitched the game, every
  game minute. `recompute` walks a snapshot of the running generators (registrations arrive mid-pass), clears
  `dirty` at its start (a change made meanwhile gets the next pass), swaps `TGM.state` in at its end; the per-second
  `cutAll` is skipped while a pass runs (the job cuts at its end).
- `media/lua/shared/TienGeneratorManager_Jobs.lua`: the time-sliced job scheduler, a copy of ZomboidFixesB42's
  (`TGM.Jobs`: Start, Step, IsRunning, Finish...); `Step` does nothing outside a job, so the clients' synchronous
  passes call the same `recompute`.
- `media/lua/client/TienGeneratorManager_Client.lua`: multiplayer client loop (cosmetic recompute + reassert for the Info
  window), menu entry, replies, vanilla Info window override, world highlight + screen markers. The client's recompute
  runs only while the Info window (`getRichText` with displayStats, every update) or a map window (`prerender`) calls
  `TGM.wantState(genKey)`, and only over those generators' reach (`recompute(withNames, onlyKeys)`: their byGen
  entries are exact, since a device is billed only to a generator that reaches it and `resolve` still weighs every
  generator; cut / room tables then cover only those reaches): a pass walks ~11,600 squares per running generator
  (range 20, vr 3) in one frame, and running it for every generator every 2 s plus each game minute stuttered a base
  with a few generators every 2-4 s (2026-10-20). Squares are deduplicated by a number key and tested with
  `hasDevice` before any list or string is built. The server still runs a full pass whenever dirty (every game minute
  at least), as a job.
- `media/lua/client/TienGeneratorManager_Range.lua`: Show range / Show devices (Generator submenu; replaces the
  Generator Range mod, workshop 3785933155). Range = WorldMarkers grid square markers with the mod's own
  `media/textures/highlights/tgm_fill.png`: `FBORenderWorldMarkers` draws a flat floor quad of `size * 0.69` tiles
  from the centre (size 0.5 / 0.69 = one tile, seamless) and maps only the vanilla circle textures, so any other name
  is drawn untextured (VBORenderer `textureId == null` disables GL_TEXTURE_2D) = flat colour, twice (overlay quad
  too). `GridSquareMarker.init` still loads the png (missing = error). Alpha always fades between alphaMin/alphaMax:
  steady = fadeSpeed 0, min = max. Drawn only on the player's floor (`m.z == player.getZ()`).
  Devices = `TGM.Highlight` source "devices" (client file keeps named sources with their own colours).
- `media/lua/client/TienGeneratorManager_Map.lua`: the map window (fixed viewport, wheel zoom around the cursor,
  right-drag pan, `setStencilRect` clip, strokes (a grid walk from the last mouse position in cell units, on every
  mouse move: mouse events come once a frame, so a fast drag jumps several cells) sent in batches of 2000 keys since the server reads at most 5000 per
  request; hover = world highlight of the square's devices, right-click = vanilla pick-up style picture of the
  square + device list pinned beside it).
  Connect/Disconnect/Auto all (after an `ISModalDialog`) act on the floor shown: they set that floor's default
  `TGM["*<z>"]` (`TGM.floorKey(z)`) and clear the own settings of that floor's squares (`set` with `all = true,
  floor = z`): one entry covers every square of the floor in reach, unloaded ones and future devices included;
  `settingAt(gen, key, z)` = own setting, else the floor's default, else auto.
- Sandbox: `CutPower` (off = red counts as auto, cut devices come back: for uninstalling), `UnplugFridges`.

## Unloaded generators (2026-10-22)

- The engine keeps powering squares from an unloaded generator: each chunk saves `generatorsTouchingThisChunk`
  (generator positions, written and read with the chunk) and `checkForMissingGenerators` (from
  `IsoGenerator.chunkLoaded`) drops a position only once that generator's square is loaded and it is off;
  `removeFromWorld` touches no list. An unloaded generator burns nothing; its first update after loading drains every
  missed hour at once at the `totalPowerUsing` it has then (restored from modData `totalPowerDraw` at load, then
  recomputed geometrically), stopping it at fuel 0 or condition 0. `lastHour` is private (no getter).
- Before this the mod counted only loaded generators, so with the generator unloaded and its devices loaded (a player
  at the edge of the loaded area) red squares were given back while the engine still powered them, and the registry
  was lost on restart and kept across worlds in single player.
- Now the registry is the world's global mod data (`TGM.STORE`, server and single player, reset per world in
  `OnInitGlobalModData`); each entry keeps the last known `active`, `settings` (the generator's own table), `fuel`,
  `rate` (`getTotalPowerUsing()`, fuel an hour) and `hour` (`TGM.noteLive`, every second while loaded). Unloaded:
  `TGM.awayState` = running (counted in `resolve` with its stored settings) until `TGM.fuelLeft` (whole hours, as the
  engine drains) reaches 0, then dry: a square the engine still powers (`haveElectricity`) and no running generator
  reaches resolves `OFF` and is cut like an outage. Passes walk an unloaded generator only when a chunk of its reach is
  loaded (`TGM.anyLoadedNear`, one floor-0 square per chunk). Back loaded for 2 s (`SETTLE_SECONDS`, after the engine's
  catch-up): `settleReturn` sets the billed fuel, stops it if that ran out, starts it again if only the engine's rate
  ran it dry (fuel 0, condition > 0). Clients' registries carry none of this (their passes feed the windows only).
- Harness (2026-10-22, lupa / Lua 5.5): `scratchpad/tgm_away/harness.lua` runs the shared, Jobs and server files
  against mocked squares, a generator and a stove (red cut and kept cut while away, green kept on, dry after the
  billed hours, settle stops / corrects / restarts, registry back after a restart, empty in a new world): 21 checks;
  the previous HEAD fails the "kept cut while away" one.

## Power is per square and cannot be removed

- `IsoGridSquare.haveElectricity()` = not (exterior and !AllowExteriorGenerator) and
  `chunk.isGeneratorPoweringSquare(x, y, z)`, which walks the chunk's `generatorsTouchingThisChunk` (8x8 squares, every
  floor) with `IsoGenerator.isPoweringSquare` (floors gz ± `GeneratorVerticalPowerRange`, clamped -32..31; distance of
  square centres <= `GeneratorTileRange`). `setHaveElectricity` is a deprecated no-op (only updates light switches).
  `setSurroundingElectricity` rebuilds the chunk lists on activation, chunk load and (clients) lighting passes. So an
  unpowered square is emulated: devices switched off and remembered, fridges unplugged, all given back with power.
- Light switches reach further: `IsoLightSwitch.canSwitchLight` → `hasElectricityAround` (~421) is true when the
  switch's square or any of the 8 around it on its floor or the 9 below has `haveElectricity()` (pre-shutoff: building
  squares). So a lamp / flood light (GroupName Flood, CustomName Lights: lightR, LightRadius 24, no streetlight flag)
  one tile past a generator's circle, or one floor above its top floor, is lit, and `setSurroundingElectricity` never
  bills it. The mod resolves light switches with that rule (`TGM.reachesAround`, `resolve(..., light)`,
  `resolveDevice`), scans and draws one tile and one floor further, and accepts keys there (`nearRange`).
  LightingJNI (~262) asks `lightSwitch.canSwitchLight()` for a switch's light source, `sq.haveElectricity()` otherwise.
- `IsoObject.couldBePoweredByGenerator()`: base = piped fuel or a fridge/freezer container; true for IsoStove,
  IsoTelevision, IsoRadio, IsoClothingWasher/Dryer, IsoCombination/StackedWasherDryer, IsoCarBatteryCharger;
  IsoLightSwitch = not a street light; IsoWorldInventoryObject false. `getGeneratorPowerConsumption()`: fridge 0.08,
  fridge+freezer 0.13, pump 0.03, light 0.002 while on, stove 0.09, TV 0.03, radio 0.01 (not on batteries), washer/dryer
  0.09, charger 0.05; 0 while off.
- Fuel: `IsoGenerator.update` (server and SP only; returns early on clients) drains, per game hour since `lastHour`,
  `totalPowerUsing * GeneratorFuelConsumption`. `getTotalPowerUsing()` returns that product (a float),
  `setTotalPowerUsing` takes the raw value. After a chunk loads the first update drains the missed hours at whatever
  `totalPowerUsing` is then (the engine's geometric value; cut devices are really off, so only shared squares are
  over-billed for that catch-up).

## Switching devices on the server (all sync to clients)

- Light: `setActive(on, false, true)` (third = ignore `canSwitchLight`) → `switchLight` (room lights: sets
  `room.def.lightsActive` and every switch of the room, `GameServer.sendMetaGrid`) + `syncIsoObject`. A switch is a room
  switch (private `lightRoom`) exactly when its sprite has no `lightR` property; lamps have one.
- Stove/microwave (IsoStove): `setActivated` + `sync()`; `Toggle()` is what ISToggleStoveAction uses.
- Washer / dryer / combo: `setActivated` + `sendObjectChange(IsoObjectChange.WASHER_STATE / DRYER_STATE)` (vanilla
  ISToggleClothingWasher etc.). Stacked washer-dryer: `setWasherActivated` / `setDryerActivated` (no vanilla Lua caller;
  synced the same way, untested).
- Charger: `setActivated` + `sync()` (ISActivateCarBatteryChargerAction). TV/radio: `getDeviceData():setIsTurnedOn(b)`
  transmits itself (`transmitDeviceDataState`); battery-powered ones are left alone.

## Fridges

- `ItemContainer.isPowered()` → `parent.checkObjectPowered()` → `ItemContainer.isObjectPowered(obj, true)` → square
  power. `getTemperature()`: `customTemperature` if non-zero, else 0.2 for a powered fridge/freezer, else 1.0 (or the
  shutoff-day warm-up). `customTemperature` is not enough: `Food` ageing in a fridge/freezer is slowed while
  `getSourceGrid().haveElectricity()` (~756), freezing needs `isInFreezer && isPowered()` (`isFreezing` ~2163).
- Every one of those starts with `isFridge()/isFreezer()` = container type. Unplugging = `setType("tgm_fridge" /
  "tgm_freezer")`, originals in modData `TGM_types`; the type is saved (`ItemContainer.save`); clients get it with
  `obj:sendObjectChange(IsoObjectChange.CONTAINERS)` (server only; clients rebuild every container in place,
  `IsoObject.loadChange`). `transmitCompleteItemToClients` would send AddItemToMap (a second copy), not that.
  Loot window: `IGUI_ContainerTitle_<type>` and `ContainerButtonIcons[type]`.
- A mod removed while fridges are unplugged leaves plain containers: turn CutPower off and visit the bases first.

## Fridges on 42.23 (traced in 42.23.0-RC4, 2026-12-11; the `42.23` folder)

- Vanilla has a plug: `IsoObject.setIsUnplugged(b)` (`@UsedFromLua`; Plug In / Unplug world menu for any `canUnplug()`
  object = one with a fridge or freezer container, `ISPlugUnplugAction:complete` on the server). It calls
  `IsoGenerator.updateGenerator(square)` and `sync()` (also every part of a multi-tile object); `syncIsoObjectSend`
  carries the flag for `canUnplug` objects and clients apply it and fire `OnContainerUpdate`. Saved in
  `IsoObject.save` (bits flag 16384). Effects: `checkObjectPowered()` false (so `ItemContainer.isPowered`,
  `getTemperature` 1.0, no freezing), `Food.updateAge` (~768) skips the fridge factor and the shutoff branch,
  `getGeneratorPowerConsumption()` 0, `IsoGenerator` skips it (~319); the loot window adds "Unplugged" to the title.
- So the `42.23` server unplugs with it and marks its own (modData `TGM_unplugged`); a player's own Unplug has no mark
  and is never plugged back; a player plugging in a marked fridge on a cut square is unplugged again by the next
  `cutAll` (every second), like any switched device. Fridges with the 42.22 type swap (`TGM_types`) get their types
  back when their square is seen (`onSquareLoaded` marks it), and the real plug at once if still cut.
- Harness (lupa, `scratchpad/tgm_unplug/harness.lua` on the second Windows PC): real shared, Jobs and server files,
  one fridge square, `resolveDevice` forced: cut / player plug-in undone / power back, player's own unplug kept, old
  swap converted (cut) and restored (powered), UnplugFridges off: 12 checks; the `42` folder fails the first.

## Highlights

- Outlines (`FBORenderObjectOutline`) only draw for objects the game draws (`renderInfo.layer` not None, alpha > 0),
  so devices on a cut-away or covered floor need the screen-layer markers (`OnPreUIDraw`, `isoToScreenX/Y` = absolute
  screen pixels with zoom, `getRenderer():render(tex, x, y, w, h, r, g, b, a, nil)`, the only overload).
- `ISInventoryPage.OnObjectHighlighted(playerNum, obj, bool)` keeps the loot window from repainting it.

## Networking

- The server has no event for a generator placed on a loaded chunk (`OnObjectAdded` fires only on clients), so clients
  send `register` (on placement and when opening the map); `LoadGridsquare` registers on chunk load everywhere.
- `set {gx, gy, gz, keys, state}`: generator must exist, keys in its reach, player within reach + 5 tiles,
  `SafeHouse.isSafehouseAllowInteract`. Reply `applied` to everyone, `refused {reason}` to the sender. Single player
  calls `applySet` directly (sendServerCommand does nothing outside a server).
- Marks (`TGM_wasOn`, `TGM_types`) are object modData, saved in the server's chunks; `LoadGridsquare` finds them again.

## Testing

- `scratchpad/tgm_test/harness.lua` style: run shared + server files in luaj (`java -cp luaj.jar lua harness.lua <lua
  dir>`) against mocked squares/generators/devices (30 checks on 2026-10-11). On 2026-10-21 a harness loaded the
  HEAD and the new shared file side by side (600 devices, 3 overlapping generators, CutPower on) and checked: same
  byGen totals, device squares, labels and cut squares; `recompute(…, onlyKeys)` per generator = its full-pass
  entry; the pass as a job yielding every ~4 squares = the full pass, a `dirty` set mid-pass survives, a generator
  registered mid-pass does no harm (7 checks). Mock clock: advance it a little per `getTimestampMs` call, or the
  job's budget is spent before it runs.
- Local dedicated server: `ProjectZomboidServer.bat` in the game folder.
