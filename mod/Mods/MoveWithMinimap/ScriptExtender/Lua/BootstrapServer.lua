-- Server side: receive minimap-click coords from the client, resolve the
-- clicking user's currently-piloted character via Osiris, pathfind-validate,
-- then issue Osi.CharacterMoveToPosition.

local NULL_GUID = "NULL_00000000-0000-0000-0000-000000000000"

-- SE UserID layout: a 32-bit int packed as (peerId << 16) | localId.
-- The peerId identifies a network connection (one per machine); the localId
-- distinguishes multiple users sharing a connection (couch co-op).
local function peerOf(userID)
    return math.floor(userID / 0x10000)
end

-- The net listener delivers a peer-level userID (localId=0); Osi expects a
-- per-user ID (localId>=1). Compose the per-user ID for the first (and in
-- SP/standard online MP, only) user on that peer.
local function firstUserOnPeer(peerLevelUserID)
    return peerOf(peerLevelUserID) * 0x10000 + 1
end

-- Resolve the character this user is currently piloting via Osi.
--
-- Why this lives server-side, not client-side: client-side resolution via
-- GetAllEntitiesWithComponent("ClientControl") is ambiguous when the party
-- is split across multiple chains (combat fans the engine into "in-combat
-- chain" + "out-of-combat chain", each carrying a ClientControl entity).
-- Picking ents[1] would silently target the wrong character.
-- Osi.GetCurrentCharacter is the engine's authoritative answer.
--
-- TODO(couch-coop): for multiple users on a single peer, firstUserOnPeer
-- always returns user 1 — we'd resolve user 1's character even if user 2
-- clicked. Same known limitation as the prior peer-comparison authorization.
local function resolveActor(userID)
    local actor = Osi.GetCurrentCharacter(firstUserOnPeer(userID))
    if not actor or actor == NULL_GUID then return nil end
    return actor
end

-- Pick a Y to pathfind to. GetHeightsAt returns one entry per terrain layer at
-- (x, z) — outdoor scenes typically have two (cave below + surface above);
-- indoor multi-floor returns one per floor. Try each in order of distance from
-- the actor's current Y, pick the first that's pathfind-reachable. This
-- naturally implements "click below balcony → walk to your floor (the one
-- closer to your Y), don't magically appear on the balcony."
--
-- Two-stage reachability: GoalFound (returned by Ext.Level.FindPath) plus a
-- snap-distance check on path.TargetAdjusted. GoalFound alone is too permissive
-- — the engine returns true for "found the closest reachable tile," not "reached
-- the actual click." Empirically (WLD_Main_A, 2026-04-18) walkable clicks snap
-- ≤1m (natural ~1m navmesh grid); the sliver-behind-tent bug snapped 2.86m
-- because the engine had to find a faraway walkable tile. Threshold of 1.5m
-- catches that without false-rejecting normal navmesh-cell snaps.
-- TODO: mods that ship custom navmesh / non-standard tile sizes may invalidate
-- this constant.
local MAX_SNAP_DISTANCE = 1.5
local function pickReachableY(actorEntity, actorY, x, z)
    local heights = Ext.Level.GetHeightsAt(x, z)
    if not heights or #heights == 0 then return nil end
    local ordered = {}
    for i, h in ipairs(heights) do ordered[i] = h end
    table.sort(ordered, function(a, b) return math.abs(a - actorY) < math.abs(b - actorY) end)
    for _, y in ipairs(ordered) do
        -- Outer pcall guards CreateRequest itself; inner pcall guards the
        -- field reads. ReleasePath runs unconditionally in the path-alive
        -- branch so a raise from any of the above doesn't leak the handle.
        local okBPI, path = pcall(Ext.Level.BeginPathfindingImmediate, actorEntity, {x, y, z})
        if okBPI and path then
            local goalFound, snapDist = false, nil
            pcall(function()
                goalFound = Ext.Level.FindPath(path)
                if goalFound then
                    local ta = path.TargetAdjusted
                    local taX, taZ = ta[1] or ta.x, ta[3] or ta.z
                    if taX and taZ then
                        local dx, dz = taX - x, taZ - z
                        snapDist = math.sqrt(dx * dx + dz * dz)
                    end
                end
            end)
            Ext.Level.ReleasePath(path)
            if goalFound and snapDist and snapDist <= MAX_SNAP_DISTANCE then return y end
        end
    end
    return nil
end

Ext.RegisterNetListener("MWM_Move", function(_channel, payload, userID)
    local ok, data = pcall(Ext.Json.Parse, payload)
    if not ok or type(data) ~= "table" then
        Ext.Utils.PrintWarning("MoveWithMinimap: server got malformed payload: " .. tostring(payload))
        return
    end
    local x, z = data.x, data.z
    if type(x) ~= "number" or type(z) ~= "number" then
        Ext.Utils.PrintWarning("MoveWithMinimap: server got non-numeric x/z in payload")
        return
    end

    local actor = resolveActor(userID)
    if not actor then
        Ext.Utils.PrintWarning(string.format(
            "MoveWithMinimap: couldn't resolve current character for user %s; click dropped", tostring(userID)))
        return
    end
    -- Log the resolve before the gates so wrong-actor regressions show up
    -- even when a downstream gate (combat / dialog / dead) drops the click.
    Ext.Utils.PrintWarning(string.format(
        "MoveWithMinimap: click at (%.2f, %.2f) resolved to actor %s [user=%s]",
        x, z, tostring(actor), tostring(userID)))

    -- IsInteractionDisabled covers dialog-active, cutscene, and any other
    -- engine state that suspends player interaction. Without this gate, a
    -- click during dialogue silently issues a queued move that fires when
    -- control returns.
    if Osi.IsInteractionDisabled(actor) == 1 then
        Ext.Utils.PrintWarning("MoveWithMinimap: actor interaction disabled (dialog/cinematic); click dropped")
        return
    end

    -- Dead and unconscious-at-0-HP can't move; skip the wasted Osi call.
    if Osi.IsDead(actor) == 1 or (Osi.GetHitpoints(actor) or 0) <= 0 then
        Ext.Utils.PrintWarning("MoveWithMinimap: actor is dead or downed; click dropped")
        return
    end

    -- Combat uses turn-based movement budgeted by AP; free-form pathfind clicks
    -- bypass that economy. Drop clicks during combat — the player should use the
    -- normal in-combat movement UI.
    if Osi.IsInCombat(actor) == 1 then
        Ext.Utils.PrintWarning("MoveWithMinimap: actor is in combat; click dropped")
        return
    end

    local actorEntity = Ext.Entity.Get(actor)
    if not actorEntity then
        Ext.Utils.PrintWarning("MoveWithMinimap: server couldn't get actor entity handle; ignoring move")
        return
    end

    local _, actorY, _ = Osi.GetPosition(actor)
    local y = pickReachableY(actorEntity, actorY or 0, x, z)
    if not y then
        Ext.Utils.PrintWarning(string.format(
            "MoveWithMinimap: no reachable Y at (%.2f, %.2f) for actor at y=%.2f; click dropped", x, z, actorY or 0))
        return
    end

    -- Purge first so a fresh click cancels any in-flight move and the actor
    -- diverts. PurgeOsirisQueue (vs FlushOsirisQueue, which executes pending
    -- instantly — ask me how I know) has the discard semantics we want. Only
    -- purge right before we actually issue: a dropped click should not cancel
    -- a walk in progress.
    -- Blast-radius note: Purge clears OTHER queued character commands too
    -- (combat actions, dialog requests). Narrow in practice since this handler
    -- only fires on deliberate minimap clicks, but worth knowing if you ever
    -- debug "where did my queued combat action go."
    Osi.PurgeOsirisQueue(actor, 0)
    Osi.CharacterMoveToPosition(actor, x, y, z, "Run", "", 0)
    Ext.Utils.PrintWarning(string.format(
        "MoveWithMinimap: server moved %s to (%.2f, %.2f, %.2f) [click=(%.2f, %.2f); user=%s]",
        tostring(actor), x, y, z, x, z, tostring(userID)))
end)

-- Engagement-stop: when a player character enters combat mid-walk, abort any
-- in-flight Osiris move so they stop at the engagement boundary instead of
-- walking through. Osi.CharacterMoveToPosition is a scripted-movement primitive
-- that bypasses the engine's normal player-input interrupt-on-engagement
-- behavior — without this hook an MWM walk continues blindly into combat.
--
-- Filtered to entities with the Player component so mob combat-entry doesn't
-- get its queues purged. PurgeOsirisQueue is idempotent (no-op on empty queue),
-- so re-fires (combat-end-then-restart) are safe.
--
-- Blast radius: same as the Purge in the move handler — clears OTHER queued
-- Osiris commands for the actor (combat actions, dialog requests). Acceptable
-- here because combat entry is exactly the moment those queues should reset.
Ext.Entity.OnCreate("IsInCombat", function(entity)
    local uuid = nil
    pcall(function() uuid = entity.Uuid.EntityUuid end)
    if not uuid then return end
    local isPlayer = false
    pcall(function() isPlayer = entity.Player ~= nil end)
    if not isPlayer then return end
    Osi.PurgeOsirisQueue(uuid, 0)
    Ext.Utils.PrintWarning(string.format(
        "MoveWithMinimap: %s entered combat; purged Osiris queue (engagement-stop)", uuid))
end)

Ext.Utils.PrintWarning("MoveWithMinimap: server-side MWM_Move listener registered")
