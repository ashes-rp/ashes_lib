--[[
    sync_util.lua — Shared transport, batch accumulator, and AoI tracker
    for the sync_grid / sync_map modules.

    Provides:
      SyncTransport      — event registration/firing with per-channel namespacing
      BatchAccumulator   — server-side mutation batching with configurable flush interval
      AoITracker         — server-side area-of-interest position tracking and diffing

    Usage (internal — consumed by sync_grid.lua and sync_map.lua):
      local util = require('modules.sync_util')
      local transport = util.SyncTransport('my_channel')
      local batch     = util.BatchAccumulator(100, on_flush)
      local aoi       = util.AoITracker(200.0, 500)
]]

local IS_SERVER = IsDuplicityVersion()

-- ── SyncTransport ───────────────────────────────────────────────────────────

local SyncTransport = {}
SyncTransport.__index = SyncTransport

--- Create a namespaced event transport for a sync channel.
-- @param channel  Unique string identifying this sync instance
function SyncTransport.new(channel)
    return setmetatable({
        channel  = channel,
        prefix   = 'ashes:sync:' .. channel .. ':',
        handlers = {},
    }, SyncTransport)
end

--- Full event name for a given suffix.
function SyncTransport:event(suffix)
    return self.prefix .. suffix
end

--- Register a net event handler. Stores the handler reference for cleanup.
function SyncTransport:on(suffix, handler)
    local name = self:event(suffix)
    RegisterNetEvent(name)
    local ref = AddEventHandler(name, handler)
    self.handlers[#self.handlers + 1] = { name = name, ref = ref }
    return ref
end

--- Server → specific client.
function SyncTransport:emitClient(suffix, target, ...)
    TriggerClientEvent(self:event(suffix), target, ...)
end

--- Server → all clients.
function SyncTransport:emitAllClients(suffix, ...)
    TriggerClientEvent(self:event(suffix), -1, ...)
end

--- Client → server.
function SyncTransport:emitServer(suffix, ...)
    TriggerServerEvent(self:event(suffix), ...)
end

--- Remove all registered handlers.
function SyncTransport:destroy()
    for _, h in ipairs(self.handlers) do
        RemoveEventHandler(h.ref)
    end
    self.handlers = {}
end

setmetatable(SyncTransport, { __call = function(_, ...) return SyncTransport.new(...) end })

-- ── BatchAccumulator (server-only) ──────────────────────────────────────────

local BatchAccumulator = {}
BatchAccumulator.__index = BatchAccumulator

--- Create a batch accumulator that flushes queued operations on a timer.
-- @param interval_ms  Flush interval in milliseconds (default 100)
-- @param on_flush     Callback receiving the ops array: function(ops)
function BatchAccumulator.new(interval_ms, on_flush)
    local self = setmetatable({
        interval = interval_ms or 100,
        on_flush = on_flush,
        queue    = {},
        seq      = 0,
        running  = false,
    }, BatchAccumulator)
    if IS_SERVER then
        self:_start()
    end
    return self
end

--- Push an operation into the batch queue.
function BatchAccumulator:push(op)
    self.seq = self.seq + 1
    op.seq = self.seq
    self.queue[#self.queue + 1] = op
end

--- Current sequence number.
function BatchAccumulator:currentSeq()
    return self.seq
end

--- Start the flush loop.
function BatchAccumulator:_start()
    if self.running then return end
    self.running = true
    local this = self
    Citizen.CreateThread(function()
        while this.running do
            Citizen.Wait(this.interval)
            if #this.queue > 0 and this.running then
                local ops = this.queue
                this.queue = {}
                if this.on_flush then
                    this.on_flush(ops)
                end
            end
        end
    end)
end

--- Stop the flush loop and discard queued ops.
function BatchAccumulator:destroy()
    self.running = false
    self.queue = {}
end

setmetatable(BatchAccumulator, { __call = function(_, ...) return BatchAccumulator.new(...) end })

-- ── AoITracker (server-only) ────────────────────────────────────────────────

local AoITracker = {}
AoITracker.__index = AoITracker

--- Create an area-of-interest tracker.
-- @param radius       Visibility radius
-- @param interval_ms  Position tick interval in milliseconds (default 500)
-- @param on_enter     Callback: function(player_src, handles_array)
-- @param on_leave     Callback: function(player_src, handles_array)
-- @param get_points   Function returning an iterator/table of all points:
--                     { handle = { x=, y=, z= }, ... }
function AoITracker.new(radius, interval_ms, on_enter, on_leave, get_points)
    local self = setmetatable({
        radius      = radius,
        radius_sq   = radius * radius,
        interval    = interval_ms or 500,
        on_enter    = on_enter,
        on_leave    = on_leave,
        get_points  = get_points,
        positions   = {},   -- player_src -> { x, y, z }
        visible     = {},   -- player_src -> { [handle] = true, ... }
        running     = false,
    }, AoITracker)
    if IS_SERVER then
        self:_start()
    end
    return self
end

--- Compute which handles are visible to a player at (px, py, pz).
-- @return set { [handle] = true, ... }
function AoITracker:_computeVisible(px, py, pz)
    local rsq = self.radius_sq
    local vis = {}
    local points = self.get_points()
    for handle, pt in pairs(points) do
        local dx = pt.x - px
        local dy = pt.y - py
        local dz = pt.z - pz
        if dx * dx + dy * dy + dz * dz <= rsq then
            vis[handle] = true
        end
    end
    return vis
end

--- Diff two visibility sets and fire enter/leave callbacks.
function AoITracker:_diff(src, old_vis, new_vis)
    local entered = {}
    local left = {}
    local n_enter, n_leave = 0, 0

    for h in pairs(new_vis) do
        if not old_vis[h] then
            n_enter = n_enter + 1
            entered[n_enter] = h
        end
    end

    for h in pairs(old_vis) do
        if not new_vis[h] then
            n_leave = n_leave + 1
            left[n_leave] = h
        end
    end

    if n_enter > 0 and self.on_enter then
        self.on_enter(src, entered)
    end
    if n_leave > 0 and self.on_leave then
        self.on_leave(src, left)
    end
end

--- Start the position tick loop.
function AoITracker:_start()
    if self.running then return end
    self.running = true
    local this = self
    Citizen.CreateThread(function()
        while this.running do
            Citizen.Wait(this.interval)
            if not this.running then break end

            local players = GetPlayers()
            for _, src in ipairs(players) do
                src = tonumber(src)
                local ped = GetPlayerPed(src)
                if ped and ped ~= 0 then
                    local pos = GetEntityCoords(ped)
                    this.positions[src] = { x = pos.x, y = pos.y, z = pos.z }

                    local old_vis = this.visible[src] or {}
                    local new_vis = this:_computeVisible(pos.x, pos.y, pos.z)
                    this.visible[src] = new_vis
                    this:_diff(src, old_vis, new_vis)
                end
            end
        end
    end)
end

--- Check a single mutation against all tracked players.
-- Call this from batch flush to handle data-side visibility changes.
-- @param op  { action='insert'|'remove'|'update', handle=, x=, y=, z= }
function AoITracker:checkMutation(op)
    local rsq = self.radius_sq
    for src, pos in pairs(self.positions) do
        local vis = self.visible[src]
        if not vis then vis = {}; self.visible[src] = vis end

        if op.action == 'remove' then
            if vis[op.handle] then
                vis[op.handle] = nil
                if self.on_leave then
                    self.on_leave(src, { op.handle })
                end
            end
        else
            -- insert or update: check distance
            local dx = op.x - pos.x
            local dy = op.y - pos.y
            local dz = op.z - pos.z
            local in_range = dx * dx + dy * dy + dz * dz <= rsq

            if in_range and not vis[op.handle] then
                vis[op.handle] = true
                if self.on_enter then
                    self.on_enter(src, { op.handle })
                end
            elseif not in_range and vis[op.handle] then
                vis[op.handle] = nil
                if self.on_leave then
                    self.on_leave(src, { op.handle })
                end
            end
        end
    end
end

--- Remove a player from tracking (call on playerDropped).
function AoITracker:removePlayer(src)
    self.positions[src] = nil
    self.visible[src] = nil
end

--- Get the visible set for a player (for snapshot filtering).
function AoITracker:getVisible(src)
    return self.visible[src] or {}
end

--- Get position for a player.
function AoITracker:getPosition(src)
    return self.positions[src]
end

--- Stop the AoI thread.
function AoITracker:destroy()
    self.running = false
    self.positions = {}
    self.visible = {}
end

setmetatable(AoITracker, { __call = function(_, ...) return AoITracker.new(...) end })

-- ── Chunking helper ─────────────────────────────────────────────────────────

--- Split an array into chunks of at most `size` elements.
-- @param arr   Numerically indexed table
-- @param size  Max elements per chunk (default 200)
-- @return array of chunks
local function chunk(arr, size)
    size = size or 200
    local chunks = {}
    local n = #arr
    for i = 1, n, size do
        local c = {}
        local cn = 0
        for j = i, math.min(i + size - 1, n) do
            cn = cn + 1
            c[cn] = arr[j]
        end
        chunks[#chunks + 1] = c
    end
    return chunks
end

-- ── Module exports ──────────────────────────────────────────────────────────

return {
    SyncTransport    = SyncTransport,
    BatchAccumulator = BatchAccumulator,
    AoITracker       = AoITracker,
    chunk            = chunk,
    IS_SERVER        = IS_SERVER,
}
