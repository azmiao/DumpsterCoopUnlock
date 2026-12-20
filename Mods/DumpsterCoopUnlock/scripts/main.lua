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
local LOOP = ACTOR .. ":HandleCoOpInteractibleLoopFunction"
local round
local waitingHookRegistered = false
local loopHookRegistered = false

local function valid(object)
    return object ~= nil and object:IsValid()
end

local function updateLock(current, entry)
    local actor = entry.actor
    if current.required == 0 or current.required >= current.vanilla then
        if entry.written then
            actor.CoOpInteractible_NeedCustomPlayerCount = false
            actor.CoOpInteractible_CustomPlayerCount = entry.original
            entry.written = nil
        end
        return
    end
    if entry.written == current.required and actor.CoOpInteractible_NeedCustomPlayerCount then return end
    entry.written = current.required
    actor.CoOpInteractible_CustomPlayerCount = current.required
    actor.CoOpInteractible_NeedCustomPlayerCount = true
    log("COOP_LOCK players=%d required=%d vanilla=%d actor=%s",
        current.players, current.required, current.vanilla, actor:GetFullName())
end

local function apply(current, actor)
    if not valid(actor) then return end
    local coop = actor.IsCoOpInteractible
    if coop ~= true then return end

    local custom = actor.CoOpInteractible_NeedCustomPlayerCount
    local decision
    local world = actor:GetWorld()
    if not valid(world) or world:GetAddress() ~= current.world then
        decision = "other_world"
    elseif custom ~= false then
        decision = "custom_or_missing"
    else
        current.locks[actor:GetAddress()] = { actor = actor, original = actor.CoOpInteractible_CustomPlayerCount }
        decision = current.required > 0 and current.required < current.vanilla and "apply" or "no_reduction"
    end
    log("COOP_TARGET decision=%s coop=%s custom=%s custom_count=%s actor=%s",
        decision, tostring(coop), tostring(custom),
        tostring(actor.CoOpInteractible_CustomPlayerCount), actor:GetFullName())
    if decision == "apply" then updateLock(current, current.locks[actor:GetAddress()]) end
end

local function rescan(current)
    if next(current.locks) or current.retryTicks >= 20 then return end
    current.retryTicks = current.retryTicks + 1
    if current.retryTicks ~= 4 and current.retryTicks ~= 12 and current.retryTicks ~= 20 then return end
    local actors = FindAllOf("BP_InteractableActor_C") or {}
    for _, actor in ipairs(actors) do apply(current, actor) end
    log("COOP_RESCAN tick=%d candidates=%d found=%s", current.retryTicks, #actors, tostring(next(current.locks) ~= nil))
end

local function refresh(current, source)
    if current.state["LevelHasStarted?"] ~= true then return end

    local roster = current.state.PlayerArray
    local players, vanilla = 0, #roster
    for i = 1, vanilla do
        local player = roster[i]
        if valid(player) and not player.bIsInactive and not player.bOnlySpectator then
            players = players + 1
        end
    end
    if players == current.players and vanilla == current.vanilla then return end
    local first = current.required == nil
    current.players, current.vanilla = players, vanilla
    current.required = (players * percent + 99) // 100
    if not first then
        log("COOP_UPDATE players=%d required=%d vanilla=%d source=%s", players, current.required, vanilla, source)
        for address, entry in pairs(current.locks) do
            local actor = entry.actor
            -- Do not overwrite a preset installed by the game after our initial scan.
            if not valid(actor) or actor.IsCoOpInteractible ~= true
                or (actor.CoOpInteractible_NeedCustomPlayerCount and actor.CoOpInteractible_CustomPlayerCount ~= entry.written) then
                current.locks[address] = nil
            else
                updateLock(current, entry)
            end
        end
        return
    end
    local actors = FindAllOf("BP_InteractableActor_C") or {}
    log("COOP_ROUND players=%d required=%d vanilla=%d candidates=%d waiting_hook=%s source=%s state=%s",
        players, current.required, vanilla, #actors, tostring(waitingHookRegistered), source, current.state:GetFullName())

    for _, actor in ipairs(actors) do
        apply(current, actor)
    end
end

local function onLoop(context)
    local current = round
    if not current or not valid(current.state) then return end
    local actor = context:get()
    if not valid(actor) or actor.IsCoOpInteractible ~= true then return end
    local world = actor:GetWorld()
    if not valid(world) or world:GetAddress() ~= current.world then return end
    local address = actor:GetAddress()

    -- Blueprint hooks run after the game check. Repairs affect the next iteration.
    refresh(current, "loop")
    if not current.required then return end
    local entry = current.locks[address]
    if actor.CoOpInteractible_NeedCustomPlayerCount == false then
        if not entry then
            apply(current, actor)
        else
            updateLock(current, entry)
        end
    end
    local custom = actor.CoOpInteractible_NeedCustomPlayerCount
    local threshold = custom and actor.CoOpInteractible_CustomPlayerCount or current.vanilla
    local attached = #actor.CoOpInteractible_PlayersAttached
    local last = current.checks[address]
    if last and last.attached == attached and last.threshold == threshold and last.roster == current.vanilla then return end
    current.checks[address] = { attached = attached, threshold = threshold, roster = current.vanilla }
    log("COOP_CHECK phase=post attached=%d threshold=%d vanilla=%d custom=%s enough=%s actor=%s",
        attached, threshold, current.vanilla, tostring(custom), tostring(attached >= threshold), actor:GetFullName())
end

local function registerInteractionHooks()
    if not loopHookRegistered and valid(StaticFindObject(LOOP)) then
        RegisterHook(LOOP, onLoop)
        loopHookRegistered = true
        log("COOP_DIAG loop_hook=registered")
    end
    if waitingHookRegistered or not valid(StaticFindObject(WAITING)) then return end
    RegisterHook(WAITING, function(context)
        local current = round
        local actor = context:get()
        if not current or not valid(current.state) or not valid(actor) or actor:GetWorld():GetAddress() ~= current.world then return end

        -- Use the actual waiting actor even if it was absent from the round scan.
        refresh(current, current.required and "attempt" or "first_wait")
        if current.required and actor.CoOpInteractible_NeedCustomPlayerCount == false then
            apply(current, actor)
        end

        local custom = actor.CoOpInteractible_NeedCustomPlayerCount
        local customCount = actor.CoOpInteractible_CustomPlayerCount
        local attached = actor.CoOpInteractible_PlayersAttached
        local roster = #current.state.PlayerArray
        local threshold = custom == true and customCount or roster
        log("COOP_ATTEMPT in_scope=%s target=%s vanilla_now=%d custom=%s custom_count=%s threshold=%s attached=%s actor=%s",
            tostring(actor.IsCoOpInteractible == true), tostring(current.required), roster, tostring(custom), tostring(customCount),
            tostring(threshold), tostring(attached and #attached), actor:GetFullName())
    end)
    waitingHookRegistered = true
    log("COOP_DIAG waiting_hook=registered")
end

local function start(context, source)
    local current = round
    if not current or context:get():GetAddress() ~= current.state:GetAddress() then return end

    registerInteractionHooks()
    refresh(current, source)
end

local hooksRegistered = false
RegisterInitGameStatePostHook(function(context)
    local mode = context:get()
    local state = mode.GameState
    round = nil
    if not valid(state) or not state:IsA(STATE) or UEHelpers.GetKismetSystemLibrary():IsStandalone(mode) then return end
    round = { state = state, world = state:GetWorld():GetAddress(), locks = {}, checks = {}, retryTicks = 0 }
    log("COOP_WORLD awaiting_start=true state=%s", state:GetFullName())
    registerInteractionHooks()
    if not hooksRegistered then
        RegisterHook(STATE .. ":server_StartGame", function(stateContext) start(stateContext, "server_start") end)
        RegisterHook(STATE .. ":OnRep_LevelHasStarted?", function(stateContext) start(stateContext, "level_started") end)
        LoopInGameThreadWithDelay(250, function()
            local current = round
            if not current or not valid(current.state) or current.state["LevelHasStarted?"] ~= true then return end
            registerInteractionHooks()
            refresh(current, "roster")
            rescan(current)
        end)
        hooksRegistered = true
    end
end)

RegisterBeginPlayPostHook(function(context)
    local current = round
    if not current then return end
    local actor = context:get()
    if not valid(actor) or not actor:IsA(ACTOR) then return end
    registerInteractionHooks()
    if current.required then apply(current, actor) end
end)

log("Ready: RequiredPercent=%d", percent)
