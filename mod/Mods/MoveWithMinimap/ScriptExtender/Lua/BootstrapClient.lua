-- Client side: locate the minimap WorldMap widget, subscribe to its mouse-down
-- event, read engine-computed world coords on click, and forward to the server.
-- Actor resolution is server-side (see BootstrapServer.lua resolveActor).

local lastSubscribedWidget = nil
local firstClickStateLogged = false

local function onClick(s, _args)
    -- Pause-to-think correctness: without this gate the click queues and the
    -- character walks the moment the user unpauses.
    local state = Ext.Utils.GetGameState()
    if not firstClickStateLogged then
        Ext.Utils.PrintWarning(string.format(
            "MoveWithMinimap: first-click probe — Ext.Utils.GetGameState() == %q", tostring(state)))
        firstClickStateLogged = true
    end
    if state == "Paused" then return end

    -- Read MouseWorldCoordinates off the event sender, NOT lastSubscribedWidget:
    -- Noesis can rebuild the WorldMap instance behind our back (HUD redraws,
    -- scene transitions), leaving the cached ref dangling with
    -- "Param 1: got Noesis::FrameworkElement whose lifetime has expired".
    -- pcall also covers the nil-sender case.
    local okMwc, mwc = pcall(function() return s.MouseWorldCoordinates end)
    if not okMwc or not mwc then return end
    -- Defensive fallback: smoke test surfaced a click where mwc was non-nil
    -- but .x/.y were nil (one-frame race vs IsMouseWorldCoordinatesEnabled
    -- bound to IsMouseOver). Try integer indices, drop silently if neither
    -- yields a number. BG3 is Y-up; the minimap's second component is world Z.
    local x = mwc.x or mwc[1]
    local z = mwc.y or mwc[2]
    if type(x) ~= "number" or type(z) ~= "number" then return end

    Ext.Utils.PrintWarning(string.format(
        "MoveWithMinimap: clicked at world (x=%.2f, z=%.2f)", x, z))
    Ext.ClientNet.PostMessageToServer("MWM_Move", Ext.Json.Stringify({x = x, z = z}))
end

local function findMinimap()
    local r = Ext.UI.GetRoot()
    if not r then return nil, "GetRoot nil" end
    local content = r:Find("ContentRoot")
    if not content then return nil, "ContentRoot nil" end
    for i = 1, 50 do
        local ok, c = pcall(function() return content:VisualChild(i) end)
        if ok and c then
            local n = nil; pcall(function() n = c.Name end)
            if n == "Minimap" then return c end
        end
    end
    return nil, "Minimap widget not under ContentRoot (HUD probably not built; common before GameState=Running)"
end

local function findByName(node, target, depth)
    depth = depth or 0
    if not node or depth > 12 then return nil end
    local n = nil; pcall(function() n = node.Name end)
    if n == target then return node end
    for i = 1, 50 do
        local ok, c = pcall(function() return node:VisualChild(i) end)
        if not ok or not c then break end
        local found = findByName(c, target, depth + 1)
        if found then return found end
    end
    return nil
end

local function tryAttachOnce()
    local minimap, why = findMinimap()
    if not minimap then return false, why end
    local wm = findByName(minimap, "WorldMap")
    if not wm then return false, "WorldMap widget not found inside Minimap subtree" end
    if wm == lastSubscribedWidget then return true, "already subscribed" end
    -- Subscription dies with the widget instance; we re-attach on next
    -- SessionLoaded / GameStateChanged so no need to track a SubscriptionIndex.
    local ok, err = pcall(function() wm:Subscribe("MouseLeftButtonDown", onClick) end)
    if not ok then return false, "Subscribe errored: " .. tostring(err) end
    lastSubscribedWidget = wm
    Ext.Utils.PrintWarning("MoveWithMinimap: subscribed to WorldMap MouseLeftButtonDown")
    return true, "subscribed"
end

-- The WorldMap widget appears under ContentRoot only once GameState = Running.
-- Re-arm a tick-poll on every SessionLoaded / GameStateChanged so we catch the
-- moment it shows up; cap each cycle so a permanently-broken state can't burn
-- ticks forever.
local POLL_TICK_BUDGET = 90  -- ~3s at 30Hz tick
local pollTicksRemaining = 0
local pollLastFailureReported = false

local function pollTick()
    if pollTicksRemaining <= 0 then return end
    local ok, reason = tryAttachOnce()
    if ok then
        pollLastFailureReported = false
        pollTicksRemaining = 0
        return
    end
    pollTicksRemaining = pollTicksRemaining - 1
    if pollTicksRemaining == 0 and not pollLastFailureReported then
        Ext.Utils.PrintWarning(string.format(
            "MoveWithMinimap: gave up locating WorldMap after %d ticks; last reason: %s. Will retry on next session/state event.",
            POLL_TICK_BUDGET, reason))
        pollLastFailureReported = true
        return
    end
    Ext.OnNextTick(pollTick)
end

local function startAttachPoll()
    pollTicksRemaining = POLL_TICK_BUDGET
    pollLastFailureReported = false
    Ext.OnNextTick(pollTick)
end

Ext.Events.SessionLoaded:Subscribe(function()
    Ext.Utils.PrintWarning("MoveWithMinimap: loaded")
    lastSubscribedWidget = nil
    startAttachPoll()
end)

Ext.Events.GameStateChanged:Subscribe(function()
    startAttachPoll()
end)
