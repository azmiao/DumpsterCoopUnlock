local script = "Mods/DumpsterCoopUnlock/scripts/main.lua"
local actorClass = "/Game/BP/Gameplay/Interactible/BP_InteractableActor.BP_InteractableActor_C"
local stateClass = "/Game/BP/BP_GameState.BP_GameState_C"
local waiting = actorClass .. ":SetCoOpInteractiblePlayerIsWaiting_Int"
local valid = function() return true end
local invalid = { IsValid = function() return false end }
local player = { IsValid = valid }
local spectator = { IsValid = valid, bOnlySpectator = true }
local inactive = { IsValid = valid, bIsInactive = true }

local function param(object)
    return { get = function() return object end }
end

local function class(name, super)
    return {
        IsValid = valid,
        GetSuperStruct = function() return super or invalid end,
        GetFName = function() return { ToString = function() return name end } end,
    }
end

local world, otherWorld = {}, {}
local interactable = class("BP_InteractableActor_C")
local vaultClass = class("BP_VaultDoor_C", interactable)
local function actor(kind, level, coop, preset)
    return {
        IsValid = valid,
        IsA = function(_, name) return name == actorClass end,
        GetWorld = function() return level end,
        GetClass = function() return kind end,
        GetFullName = function() return kind:GetFName():ToString() end,
        IsCoOpInteractible = coop,
        CoOpInteractible_NeedCustomPlayerCount = preset ~= nil,
        CoOpInteractible_CustomPlayerCount = preset or 0,
        CoOpInteractible_PlayersAttached = { player },
    }
end

local function state(count, extra)
    local roster = {}
    for i = 1, count do roster[i] = player end
    for _, p in ipairs(extra or {}) do roster[#roster + 1] = p end
    return {
        IsValid = valid,
        IsA = function(_, name) return name == stateClass end,
        GetWorld = function() return world end,
        GetFullName = function() return "BP_GameState_C TestMap" end,
        PlayerArray = roster,
        ["LevelHasStarted?"] = true,
    }
end

local function boot(percent)
    local game = { actors = {}, logs = {}, waitingLoaded = true }
    local env = setmetatable({
        print = function(line) game.logs[#game.logs + 1] = line end,
        loadfile = percent and function() return function() return { RequiredPercent = percent } end end or loadfile,
        require = function()
            return { GetKismetSystemLibrary = function()
                return { IsStandalone = function(_, mode) return mode.standalone end }
            end }
        end,
        RegisterInitGameStatePostHook = function(cb) game.init = cb end,
        RegisterBeginPlayPostHook = function(cb) game.begin = cb end,
        StaticFindObject = function(path)
            assert(path == waiting)
            return game.waitingLoaded and { IsValid = valid } or invalid
        end,
        RegisterHook = function(path, cb)
            local keys = {
                [waiting] = "attempt",
                [stateClass .. ":server_StartGame"] = "start",
                [stateClass .. ":OnRep_LevelHasStarted?"] = "levelStarted",
            }
            local key = assert(keys[path])
            assert(not game[key], "round transitions must not register duplicate hooks")
            game[key] = cb
        end,
        FindAllOf = function(className)
            assert(className == "BP_InteractableActor_C")
            return game.actors
        end,
    }, { __index = _G })
    assert(loadfile(script, "t", env))()
    return game
end

local function logged(game, ...)
    for _, line in ipairs(game.logs) do
        local match = true
        for i = 1, select("#", ...) do
            if not line:find(select(i, ...), 1, true) then match = false; break end
        end
        if match then return true end
    end
    return false
end

for _, case in ipairs({ { 0, 0 }, { 1, 0 }, { 2, 0 }, { 3, 0 }, { 4, 3 }, { 5, 4 }, { 8, 6 }, { 16, 12 }, { 250, 188 } }) do
    local count, required = table.unpack(case)
    local game, current = boot(), state(count)
    local lock = actor(vaultClass, world, true)
    game.actors = { lock }
    game.init(param({ GameState = current }))
    game.start(param(current))
    assert(lock.CoOpInteractible_CustomPlayerCount == required, "wrong threshold for " .. count)
    assert(lock.CoOpInteractible_NeedCustomPlayerCount == (required ~= 0))
end

local game, current = boot(), state(4, { spectator, inactive, invalid })
local subclass = class("BP_DerivedVault_C", vaultClass)
local lock = actor(subclass, world, true)
local preset = actor(vaultClass, world, true, 2)
local ordinary = actor(vaultClass, world, false)
local unrelated = actor(class("BP_OtherCoop_C", interactable), world, true)
local stale = actor(vaultClass, otherWorld, true)
game.actors = { lock, preset, ordinary, unrelated, stale }
game.init(param({ GameState = current }))
game.begin(param(lock))
assert(not lock.CoOpInteractible_NeedCustomPlayerCount, "must wait for match roster")
game.start(param(current))
assert(lock.CoOpInteractible_NeedCustomPlayerCount and lock.CoOpInteractible_CustomPlayerCount == 3)
assert(preset.CoOpInteractible_NeedCustomPlayerCount and preset.CoOpInteractible_CustomPlayerCount == 2)
assert(not ordinary.CoOpInteractible_NeedCustomPlayerCount)
assert(not unrelated.CoOpInteractible_NeedCustomPlayerCount)
assert(not stale.CoOpInteractible_NeedCustomPlayerCount)
assert(logged(game, "COOP_ROUND players=4 required=3 vanilla=7", "waiting_hook=true"))
assert(logged(game, "decision=outside_scope", "actor=BP_OtherCoop_C"))
assert(logged(game, "decision=custom_or_missing", "custom_count=2"))
assert(logged(game, "decision=not_coop", "coop=false"))
game.attempt(param(unrelated))
game.attempt(param(lock))
assert(logged(game, "COOP_ATTEMPT in_scope=false target=3", "threshold=7 attached=1", "actor=BP_OtherCoop_C"))
assert(logged(game, "COOP_ATTEMPT in_scope=true target=3", "threshold=3 attached=1", "actor=BP_DerivedVault_C"))

local late = actor(vaultClass, world, true)
for i = 1, 8 do current.PlayerArray[i] = player end
game.start(param(current))
game.begin(param(late))
assert(late.CoOpInteractible_NeedCustomPlayerCount and late.CoOpInteractible_CustomPlayerCount == 3,
    "late actors must use the match's original threshold")
local nextRound, nextLock = state(8), actor(vaultClass, world, true)
game.actors = { nextLock }
game.init(param({ GameState = nextRound }))
game.start(param(current))
assert(not nextLock.CoOpInteractible_NeedCustomPlayerCount, "stale start must not affect new round")
game.start(param(nextRound))
assert(nextLock.CoOpInteractible_CustomPlayerCount == 6, "new round must take a fresh roster")

local localLock = actor(vaultClass, world, true)
game.actors = { localLock }
game.init(param({ GameState = nextRound, standalone = true }))
game.start(param(nextRound))
game.begin(param(localLock))
assert(not localLock.CoOpInteractible_NeedCustomPlayerCount, "standalone play must stay vanilla")

local custom, customState = boot(50), state(5)
local customLock = actor(vaultClass, world, true)
custom.actors = { customLock }
custom.init(param({ GameState = customState }))
custom.start(param(customState))
assert(customLock.CoOpInteractible_CustomPlayerCount == 3, "configured percentage must round up")
assert(not boot(101).init and not boot(50.5).init, "invalid configuration must disable the mod")

local delayed, delayedState = boot(), state(10)
delayed.waitingLoaded = false
delayed.init(param({ GameState = delayedState }))
assert(logged(delayed, "COOP_WORLD awaiting_start=true"))
delayed.start(param(delayedState))
assert(logged(delayed, "COOP_ROUND players=10 required=8 vanilla=10", "candidates=0 waiting_hook=false"))
delayed.waitingLoaded = true
local delayedLock = actor(vaultClass, world, true)
delayed.begin(param(delayedLock))
delayed.attempt(param(delayedLock))
assert(logged(delayed, "COOP_ATTEMPT in_scope=true target=8", "threshold=8"))

local officeClass = class("BP_SecurityWingDoors_OneDoor_C", class("BP_SecurityWingDoors_C", interactable))
local office, officeState = boot(), state(4)
local officeDoor = actor(officeClass, world, true)
local officePreset = actor(officeClass, world, true, 2)
officeState["LevelHasStarted?"] = false
office.init(param({ GameState = officeState }))
office.start(param(officeState))
office.attempt(param(officeDoor))
assert(not officeDoor.CoOpInteractible_NeedCustomPlayerCount, "premature signals must not freeze the roster")
officeState.PlayerArray = state(10).PlayerArray
officeState["LevelHasStarted?"] = true
office.levelStarted(param(officeState))
assert(logged(office, "COOP_ROUND players=10 required=8", "candidates=0", "source=level_started"))
office.attempt(param(officeDoor))
office.attempt(param(officePreset))
assert(logged(office, "COOP_ATTEMPT in_scope=true target=8", "threshold=8", "actor=BP_SecurityWingDoors_OneDoor_C"))
assert(officeDoor.CoOpInteractible_NeedCustomPlayerCount and officeDoor.CoOpInteractible_CustomPlayerCount == 8)
assert(officePreset.CoOpInteractible_CustomPlayerCount == 2, "first interaction must keep the original preset")

local fallback, fallbackState = boot(), state(9)
local fallbackDoor = actor(officeClass, world, true)
fallback.init(param({ GameState = fallbackState }))
fallback.attempt(param(fallbackDoor))
assert(logged(fallback, "COOP_ROUND players=9 required=7", "source=first_wait"))
assert(fallbackDoor.CoOpInteractible_NeedCustomPlayerCount and fallbackDoor.CoOpInteractible_CustomPlayerCount == 7)

print("coop_unlock: OK")
