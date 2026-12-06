local function log(message, ...)
    print(string.format("[DumpsterCoopUnlock] " .. message .. "\n", ...))
end

local scriptDir = assert(debug.getinfo(1, "S").source:match("^@(.*[/\\])"))
local loadConfig = loadfile(scriptDir .. "config.lua", "t", {})
local ok, config
if loadConfig then ok, config = pcall(loadConfig) end
local percent = ok and type(config) == "table" and config.RequiredPercent
if type(percent) ~= "number" or percent % 1 ~= 0 or percent < 1 or percent > 100 then
    log("Disabled: expected RequiredPercent (1–100) in config.lua.")
    return
end

local UEHelpers = require("UEHelpers")
local STATE = "/Game/BP/BP_GameState.BP_GameState_C"
local ACTOR = "/Game/BP/Gameplay/Interactible/BP_InteractableActor.BP_InteractableActor_C"
local WAITING = ACTOR .. ":SetCoOpInteractiblePlayerIsWaiting_Int"
local lockClasses = {
    BP_BarnLockedDoor_C = true,
    BP_HouseBasementDoor_C = true,
    BP_InteractibleSafe_C = true,
    BP_SecurityWingDoors_C = true,
    BP_VaultDoor_C = true,
}
local round
local waitingHookRegistered = false

local function valid(object)
    return object ~= nil and object:IsValid()
end

local function isLock(actor)
    local class = actor:GetClass()
    while valid(class) do
        local name = class:GetFName():ToString()
        if lockClasses[name] then return true end
        if name == "BP_InteractableActor_C" then break end
        class = class:GetSuperStruct()
    end
    return false
end

local function apply(current, actor)
    if not valid(actor) then return end
    local coop = actor.IsCoOpInteractible
    local inScope = isLock(actor)
    if not inScope and coop ~= true then return end

    local custom = actor.CoOpInteractible_NeedCustomPlayerCount
    local decision
    if actor:GetWorld() ~= current.world then
        decision = "other_world"
    elseif not inScope then
        decision = "outside_scope"
    elseif coop ~= true then
        decision = "not_coop"
    elseif custom ~= false then
        decision = "custom_or_missing"
    elseif current.required == 0 or current.required >= current.vanilla then
        decision = "no_reduction"
    else
        decision = "apply"
    end
    log("COOP_TARGET decision=%s coop=%s custom=%s custom_count=%s actor=%s",
        decision, tostring(coop), tostring(custom),
        tostring(actor.CoOpInteractible_CustomPlayerCount), actor:GetFullName())
    if decision ~= "apply" then return end

    -- The vanilla server loop reads these fields before starting the unlock progress.
    actor.CoOpInteractible_CustomPlayerCount = current.required
    actor.CoOpInteractible_NeedCustomPlayerCount = true
    log("COOP_LOCK players=%d required=%d vanilla=%d actor=%s",
        current.players, current.required, current.vanilla, actor:GetFullName())
end

local function snapshot(current, source)
    if current.required or current.state["LevelHasStarted?"] ~= true then return end

    local roster = current.state.PlayerArray
    local players, vanilla = 0, #roster
    for i = 1, vanilla do
        local player = roster[i]
        if valid(player) and not player.bIsInactive and not player.bOnlySpectator then
            players = players + 1
        end
    end
    current.players, current.vanilla = players, vanilla
    current.required = (players * percent + 99) // 100
    local actors = FindAllOf("BP_InteractableActor_C") or {}
    log("COOP_ROUND players=%d required=%d vanilla=%d candidates=%d waiting_hook=%s source=%s state=%s",
        players, current.required, vanilla, #actors, tostring(waitingHookRegistered), source, current.state:GetFullName())

    for _, actor in ipairs(actors) do
        apply(current, actor)
    end
end

local function registerWaitingHook()
    if waitingHookRegistered or not valid(StaticFindObject(WAITING)) then return end
    RegisterHook(WAITING, function(context)
        local current = round
        local actor = context:get()
        if not current or not valid(actor) or actor:GetWorld() ~= current.world then return end

        -- Use the actual waiting actor even if it was absent from the round scan.
        snapshot(current, "first_wait")
        if current.required and actor.CoOpInteractible_NeedCustomPlayerCount == false then
            apply(current, actor)
        end

        local custom = actor.CoOpInteractible_NeedCustomPlayerCount
        local customCount = actor.CoOpInteractible_CustomPlayerCount
        local attached = actor.CoOpInteractible_PlayersAttached
        local roster = #current.state.PlayerArray
        local threshold = custom == true and customCount or roster
        log("COOP_ATTEMPT in_scope=%s target=%s vanilla_now=%d custom=%s custom_count=%s threshold=%s attached=%s actor=%s",
            tostring(isLock(actor)), tostring(current.required), roster, tostring(custom), tostring(customCount),
            tostring(threshold), tostring(attached and #attached), actor:GetFullName())
    end)
    waitingHookRegistered = true
    log("COOP_DIAG waiting_hook=registered")
end

local function start(context, source)
    local current = round
    if not current or context:get() ~= current.state or current.required then return end

    registerWaitingHook()
    snapshot(current, source)
end

local hooksRegistered = false
RegisterInitGameStatePostHook(function(context)
    local mode = context:get()
    local state = mode.GameState
    round = nil
    if not valid(state) or not state:IsA(STATE) or UEHelpers.GetKismetSystemLibrary():IsStandalone(mode) then return end
    round = { state = state, world = state:GetWorld() }
    log("COOP_WORLD awaiting_start=true state=%s", state:GetFullName())
    registerWaitingHook()
    if not hooksRegistered then
        RegisterHook(STATE .. ":server_StartGame", function(stateContext) start(stateContext, "server_start") end)
        RegisterHook(STATE .. ":OnRep_LevelHasStarted?", function(stateContext) start(stateContext, "level_started") end)
        hooksRegistered = true
    end
end)

RegisterBeginPlayPostHook(function(context)
    local current = round
    if not current then return end
    local actor = context:get()
    if not valid(actor) or not actor:IsA(ACTOR) then return end
    registerWaitingHook()
    if current.required then apply(current, actor) end
end)

log("Ready: RequiredPercent=%d", percent)
