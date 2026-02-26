--[[
    sync_grid.lua — Server-authoritative synced wrapper for SpatialGrid.

    Server: full mutation API (insert, remove, update, clear) with automatic
    replication to clients via batched deltas and chunked snapshots.

    Client: read-only replica (query, nearest, count) that auto-requests a
    snapshot on creation and applies incoming deltas.

    Supports two sync modes:
      'full' — all data broadcast to all clients (default)
      'aoi'  — area-of-interest filtering per player

    Usage:
      local SyncGrid = require('modules.sync_grid')()

      -- Server
      local grid = SyncGrid('plants', { cell_size = 128, mode = 'full' })
      local h = grid:insert(100, 200, 50, { type = 'plant' })

      -- Client
      local grid = SyncGrid('plants')
      local nearby = grid:query(100, 200, 50, 30)
]]

local SpatialGrid = require('modules.spatial_grid')()
local util        = require('modules.sync_util')

local SyncTransport    = util.SyncTransport
local BatchAccumulator = util.BatchAccumulator
local AoITracker       = util.AoITracker
local chunk            = util.chunk
local IS_SERVER        = util.IS_SERVER

local math_floor = math.floor
local CHUNK_SIZE = 200

-- ── cell_key (duplicated from spatial_grid.lua for client-side insert) ──────

local function cell_key(gx, gy, gz)
    return (gx * 0x100000 + gy) * 0x100000 + gz
end

-- ── Client-side insert with server-assigned handle ──────────────────────────

local function client_insert(grid, handle, x, y, z, data)
    local inv = grid.inv_cell
    local gx = math_floor(x * inv)
    local gy = math_floor(y * inv)
    local gz = math_floor(z * inv)

    local point = { id = handle, x = x, y = y, z = z, gx = gx, gy = gy, gz = gz, data = data }

    grid.points[handle] = point

    local k = cell_key(gx, gy, gz)
    local bucket = grid.cells[k]
    if not bucket then
        bucket = {}
        grid.cells[k] = bucket
    end
    bucket[handle] = point

    grid.size = grid.size + 1
    -- Keep next_id above any server handle to avoid collisions if ever needed
    if handle >= grid.next_id then
        grid.next_id = handle + 1
    end
end

-- ═══════════════════════════════════════════════════════════════════════════
-- SERVER
-- ═══════════════════════════════════════════════════════════════════════════

local function createServer(channel, opts)
    opts = opts or {}
    local cell_size     = opts.cell_size or 128
    local mode          = opts.mode or 'full'
    local aoi_radius    = opts.aoi_radius
    local aoi_update_ms = opts.aoi_update_ms or 500
    local batch_ms      = opts.batch_ms or 100

    if mode == 'aoi' then
        assert(aoi_radius, "SyncGrid: mode='aoi' requires aoi_radius")
    end

    local grid      = SpatialGrid(cell_size)
    local transport = SyncTransport(channel)
    local aoi       = nil

    local self = { _grid = grid, _transport = transport, _destroyed = false }

    -- ── Snapshot builder ────────────────────────────────────────────────

    local function build_snapshot(filter_set)
        local points = {}
        local n = 0
        for handle, pt in pairs(grid.points) do
            if not filter_set or filter_set[handle] then
                n = n + 1
                points[n] = { h = handle, x = pt.x, y = pt.y, z = pt.z, d = pt.data }
            end
        end
        return points
    end

    local function send_snapshot(target, seq, filter_set)
        local points = build_snapshot(filter_set)
        local chunks = chunk(points, CHUNK_SIZE)
        local total = #chunks
        if total == 0 then
            -- Send an empty snapshot so client knows it's up to date
            transport:emitClient('snapshot', target, { seq = seq, chunk_idx = 1, total_chunks = 1, points = {} })
            return
        end
        for i, c in ipairs(chunks) do
            transport:emitClient('snapshot', target, { seq = seq, chunk_idx = i, total_chunks = total, points = c })
        end
    end

    -- ── Batch flush ─────────────────────────────────────────────────────

    local function on_flush_full(ops)
        transport:emitAllClients('delta', ops)
    end

    local function on_flush_aoi(ops)
        -- For each connected player, filter ops to only those affecting visible handles
        local players = GetPlayers()
        for _, src in ipairs(players) do
            src = tonumber(src)
            local vis = aoi:getVisible(src)
            local filtered = {}
            local n = 0
            for _, op in ipairs(ops) do
                -- Include removes if the handle was visible, inserts/updates if now visible
                if op.action == 'remove' then
                    -- Always send removes — client will ignore if it didn't have it
                    n = n + 1
                    filtered[n] = op
                elseif vis[op.handle] then
                    n = n + 1
                    filtered[n] = op
                end
            end
            if n > 0 then
                transport:emitClient('delta', src, filtered)
            end
        end

        -- Also update AoI visibility for data mutations
        for _, op in ipairs(ops) do
            aoi:checkMutation(op)
        end
    end

    local flush_fn = mode == 'aoi' and on_flush_aoi or on_flush_full
    local batch = BatchAccumulator(batch_ms, flush_fn)

    -- ── AoI setup ───────────────────────────────────────────────────────

    if mode == 'aoi' then
        aoi = AoITracker(aoi_radius, aoi_update_ms,
            -- on_enter: send point data for newly visible handles
            function(src, handles)
                local ops = {}
                local n = 0
                for _, h in ipairs(handles) do
                    local pt = grid.points[h]
                    if pt then
                        n = n + 1
                        ops[n] = { action = 'insert', handle = h, x = pt.x, y = pt.y, z = pt.z, data = pt.data, seq = batch:currentSeq() }
                    end
                end
                if n > 0 then
                    transport:emitClient('delta', src, ops)
                end
            end,
            -- on_leave: send remove ops for no-longer-visible handles
            function(src, handles)
                local ops = {}
                local n = 0
                for _, h in ipairs(handles) do
                    n = n + 1
                    ops[n] = { action = 'remove', handle = h, seq = batch:currentSeq() }
                end
                if n > 0 then
                    transport:emitClient('delta', src, ops)
                end
            end,
            -- get_points: return the grid's points table
            function()
                return grid.points
            end
        )
        self._aoi = aoi
    end

    -- ── Client request handler ──────────────────────────────────────────

    transport:on('request_sync', function()
        local src = source
        local seq = batch:currentSeq()
        if mode == 'aoi' then
            -- Seed position from ped so first snapshot is filtered
            local ped = GetPlayerPed(src)
            if ped and ped ~= 0 then
                local pos = GetEntityCoords(ped)
                aoi.positions[src] = { x = pos.x, y = pos.y, z = pos.z }
                local vis = aoi:_computeVisible(pos.x, pos.y, pos.z)
                aoi.visible[src] = vis
                send_snapshot(src, seq, vis)
            else
                send_snapshot(src, seq, {})
            end
        else
            send_snapshot(src, seq, nil)
        end
    end)

    -- ── Cleanup handlers ────────────────────────────────────────────────

    AddEventHandler('playerDropped', function()
        local src = source
        if aoi then
            aoi:removePlayer(src)
        end
    end)

    AddEventHandler('onResourceStop', function(resource)
        if resource == GetCurrentResourceName() then
            self:destroy()
        end
    end)

    -- ── Mutation API ────────────────────────────────────────────────────

    function self:insert(x, y, z, data)
        local h = grid:insert(x, y, z, data)
        batch:push({ action = 'insert', handle = h, x = x, y = y, z = z, data = data })
        return h
    end

    function self:update(handle, x, y, z)
        local ok = grid:update(handle, x, y, z)
        if ok then
            batch:push({ action = 'update', handle = handle, x = x, y = y, z = z })
        end
        return ok
    end

    function self:remove(handle)
        local ok = grid:remove(handle)
        if ok then
            batch:push({ action = 'remove', handle = handle })
        end
        return ok
    end

    function self:clear()
        grid:clear()
        batch.queue = {}
        transport:emitAllClients('clear', {})
    end

    -- ── Read API (server can query too) ─────────────────────────────────

    function self:query(px, py, pz, radius)
        return grid:query(px, py, pz, radius)
    end

    function self:nearest(px, py, pz, radius)
        return grid:nearest(px, py, pz, radius)
    end

    function self:count()
        return grid:count()
    end

    -- ── Lifecycle ───────────────────────────────────────────────────────

    function self:destroy()
        if self._destroyed then return end
        self._destroyed = true
        batch:destroy()
        if aoi then aoi:destroy() end
        transport:destroy()
    end

    return self
end

-- ═══════════════════════════════════════════════════════════════════════════
-- CLIENT
-- ═══════════════════════════════════════════════════════════════════════════

local function createClient(channel)
    local grid      = SpatialGrid(128)  -- cell_size doesn't matter much for reads
    local transport = SyncTransport(channel)
    local base_seq  = 0
    local self      = { _grid = grid, _transport = transport, _destroyed = false }
    local pending_chunks = {}
    local expected_total = nil

    -- ── Snapshot handler ────────────────────────────────────────────────

    transport:on('snapshot', function(payload)
        local idx   = payload.chunk_idx
        local total = payload.total_chunks
        local seq   = payload.seq

        if idx == 1 then
            -- First chunk: reset state
            grid:clear()
            pending_chunks = {}
            expected_total = total
        end

        pending_chunks[idx] = payload.points

        -- Check if all chunks received
        local received = 0
        for _ in pairs(pending_chunks) do received = received + 1 end
        if received == expected_total then
            -- Apply all chunks in order
            for i = 1, expected_total do
                local pts = pending_chunks[i]
                if pts then
                    for _, p in ipairs(pts) do
                        client_insert(grid, p.h, p.x, p.y, p.z, p.d)
                    end
                end
            end
            base_seq = seq
            pending_chunks = {}
            expected_total = nil
        end
    end)

    -- ── Delta handler ───────────────────────────────────────────────────

    transport:on('delta', function(ops)
        for _, op in ipairs(ops) do
            if op.seq and op.seq <= base_seq then
                -- Skip stale delta (already in snapshot)
                goto continue
            end

            if op.action == 'insert' then
                -- Remove first in case of duplicate handle (AoI re-enter)
                if grid.points[op.handle] then
                    grid:remove(op.handle)
                end
                client_insert(grid, op.handle, op.x, op.y, op.z, op.data)
            elseif op.action == 'update' then
                if grid.points[op.handle] then
                    grid:update(op.handle, op.x, op.y, op.z)
                else
                    -- Point not known yet (possible race), insert it
                    if op.data then
                        client_insert(grid, op.handle, op.x, op.y, op.z, op.data)
                    end
                end
            elseif op.action == 'remove' then
                grid:remove(op.handle)
            end

            ::continue::
        end
    end)

    -- ── Clear handler ───────────────────────────────────────────────────

    transport:on('clear', function()
        grid:clear()
        base_seq = 0
    end)

    -- ── Read API ────────────────────────────────────────────────────────

    function self:query(px, py, pz, radius)
        return grid:query(px, py, pz, radius)
    end

    function self:nearest(px, py, pz, radius)
        return grid:nearest(px, py, pz, radius)
    end

    function self:count()
        return grid:count()
    end

    function self:destroy()
        if self._destroyed then return end
        self._destroyed = true
        grid:clear()
        transport:destroy()
    end

    -- ── Request initial sync ────────────────────────────────────────────

    transport:emitServer('request_sync')

    return self
end

-- ═══════════════════════════════════════════════════════════════════════════
-- Module export
-- ═══════════════════════════════════════════════════════════════════════════

local function SyncGrid(channel, opts)
    if IS_SERVER then
        return createServer(channel, opts)
    else
        return createClient(channel)
    end
end

local module = { SyncGrid = SyncGrid }
setmetatable(module, { __call = function(self) return self.SyncGrid end })
return module
