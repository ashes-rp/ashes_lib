--[[
    sync_map.lua — Server-authoritative synced wrapper for SpatialMap.

    Server: mutation API (addRegion, removeRegion, clear) with automatic
    replication to clients via batched deltas and chunked snapshots.

    Client: read-only replica (query) that auto-requests a snapshot on creation
    and applies incoming deltas.

    Adds features the base SpatialMap lacks:
      - Region IDs (server-assigned incrementing sync_id)
      - Individual region removal (removeRegion)
      - Serialization/deserialization of Rectangle and Polygon shapes

    Usage:
      local SyncMap = require('modules.sync_map')()

      -- Server
      local map = SyncMap('zones', { cell_size = 64, mode = 'full' })
      local id = map:addRegion(Rectangle(100, 200, 25, 10, 0))
      map:removeRegion(id)

      -- Client
      local map = SyncMap('zones')
      local hits = map:query(110, 205)
]]

local sm_module           = require('modules.spatial_map')
local SpatialMap, Rectangle, Polygon = sm_module()
local util                = require('modules.sync_util')

local SyncTransport    = util.SyncTransport
local BatchAccumulator = util.BatchAccumulator
local AoITracker       = util.AoITracker
local chunk            = util.chunk
local IS_SERVER        = util.IS_SERVER

local CHUNK_SIZE = 200

-- ── Serialization helpers ───────────────────────────────────────────────────

local function serialize_region(region)
    if getmetatable(region) == Rectangle then
        return {
            type   = 'rect',
            cx     = region.cx,
            cy     = region.cy,
            half_w = region.half_w,
            half_h = region.half_h,
            angle  = region.angle,
        }
    elseif getmetatable(region) == Polygon then
        local verts = {}
        for i = 1, region.n do
            verts[i] = { region.verts[i][1], region.verts[i][2] }
        end
        return {
            type  = 'poly',
            verts = verts,
        }
    else
        error('SyncMap: unknown region type — expected Rectangle or Polygon')
    end
end

local function deserialize_region(data)
    if data.type == 'rect' then
        return Rectangle(data.cx, data.cy, data.half_w, data.half_h, data.angle)
    elseif data.type == 'poly' then
        return Polygon(data.verts)
    else
        error('SyncMap: unknown serialized region type: ' .. tostring(data.type))
    end
end

--- Compute the AABB center of a region (used for AoI 2D distance checks).
local function region_center(region)
    local cx = (region.aabb_min_x + region.aabb_max_x) * 0.5
    local cy = (region.aabb_min_y + region.aabb_max_y) * 0.5
    return cx, cy
end

-- ═══════════════════════════════════════════════════════════════════════════
-- SERVER
-- ═══════════════════════════════════════════════════════════════════════════

local function createServer(channel, opts)
    opts = opts or {}
    local cell_size     = opts.cell_size or 64
    local mode          = opts.mode or 'full'
    local aoi_radius    = opts.aoi_radius
    local aoi_update_ms = opts.aoi_update_ms or 500
    local batch_ms      = opts.batch_ms or 200

    if mode == 'aoi' then
        assert(aoi_radius, "SyncMap: mode='aoi' requires aoi_radius")
    end

    local map         = SpatialMap(cell_size)
    local transport   = SyncTransport(channel)
    local aoi         = nil
    local next_id     = 1
    local regions     = {}   -- sync_id -> { region=, data= (serialized) }

    local self = { _map = map, _transport = transport, _destroyed = false }

    -- ── Rebuild the SpatialMap from the regions table ────────────────────

    local function rebuild_map()
        map:clear()
        for _, entry in pairs(regions) do
            map:addRegion(entry.region)
        end
    end

    -- ── Snapshot builder ────────────────────────────────────────────────

    local function build_snapshot(filter_set)
        local items = {}
        local n = 0
        for id, entry in pairs(regions) do
            if not filter_set or filter_set[id] then
                n = n + 1
                items[n] = { id = id, region = entry.data }
            end
        end
        return items
    end

    local function send_snapshot(target, seq, filter_set)
        local items = build_snapshot(filter_set)
        local chunks = chunk(items, CHUNK_SIZE)
        local total = #chunks
        if total == 0 then
            transport:emitClient('snapshot', target, { seq = seq, chunk_idx = 1, total_chunks = 1, regions = {} })
            return
        end
        for i, c in ipairs(chunks) do
            transport:emitClient('snapshot', target, { seq = seq, chunk_idx = i, total_chunks = total, regions = c })
        end
    end

    -- ── Batch flush ─────────────────────────────────────────────────────

    local function on_flush_full(ops)
        transport:emitAllClients('delta', ops)
    end

    local function on_flush_aoi(ops)
        local players = GetPlayers()
        local aoi_rsq = aoi_radius * aoi_radius
        for _, src in ipairs(players) do
            src = tonumber(src)
            local pos = aoi:getPosition(src)
            if pos then
                local filtered = {}
                local n = 0
                for _, op in ipairs(ops) do
                    if op.action == 'remove' then
                        n = n + 1
                        filtered[n] = op
                    elseif op.action == 'add' then
                        -- Check 2D distance from player to region center
                        local entry = regions[op.id]
                        if entry then
                            local cx, cy = region_center(entry.region)
                            local dx = cx - pos.x
                            local dy = cy - pos.y
                            if dx * dx + dy * dy <= aoi_rsq then
                                n = n + 1
                                filtered[n] = op
                            end
                        end
                    end
                end
                if n > 0 then
                    transport:emitClient('delta', src, filtered)
                end
            end
        end
    end

    local flush_fn = mode == 'aoi' and on_flush_aoi or on_flush_full
    local batch = BatchAccumulator(batch_ms, flush_fn)

    -- ── AoI setup ───────────────────────────────────────────────────────

    if mode == 'aoi' then
        -- Reuse AoITracker for position tracking, but override enter/leave
        -- with 2D region-center distance checks instead of 3D point checks.
        aoi = AoITracker(aoi_radius, aoi_update_ms,
            -- on_enter: send region data for newly visible regions
            function(src, ids)
                local ops = {}
                local n = 0
                for _, id in ipairs(ids) do
                    local entry = regions[id]
                    if entry then
                        n = n + 1
                        ops[n] = { action = 'add', id = id, region = entry.data, seq = batch:currentSeq() }
                    end
                end
                if n > 0 then
                    transport:emitClient('delta', src, ops)
                end
            end,
            -- on_leave: send remove ops
            function(src, ids)
                local ops = {}
                local n = 0
                for _, id in ipairs(ids) do
                    n = n + 1
                    ops[n] = { action = 'remove', id = id, seq = batch:currentSeq() }
                end
                if n > 0 then
                    transport:emitClient('delta', src, ops)
                end
            end,
            -- get_points: return regions as pseudo-points (2D center, z=0)
            function()
                local pts = {}
                for id, entry in pairs(regions) do
                    local cx, cy = region_center(entry.region)
                    pts[id] = { x = cx, y = cy, z = 0 }
                end
                return pts
            end
        )
        self._aoi = aoi
    end

    -- ── Client request handler ──────────────────────────────────────────

    transport:on('request_sync', function()
        local src = source
        local seq = batch:currentSeq()
        if mode == 'aoi' then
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

    function self:addRegion(region)
        local id = next_id
        next_id = next_id + 1

        local data = serialize_region(region)
        region.sync_id = id
        regions[id] = { region = region, data = data }

        -- Rebuild the underlying SpatialMap (addRegion doesn't support ID-based removal)
        map:addRegion(region)

        batch:push({ action = 'add', id = id, region = data })
        return id
    end

    function self:removeRegion(id)
        if not regions[id] then return false end
        regions[id] = nil
        rebuild_map()
        batch:push({ action = 'remove', id = id })
        return true
    end

    function self:clear()
        regions = {}
        map:clear()
        batch.queue = {}
        transport:emitAllClients('clear', {})
    end

    -- ── Read API ────────────────────────────────────────────────────────

    function self:query(px, py)
        return map:query(px, py)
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
    local map       = SpatialMap(64)
    local transport = SyncTransport(channel)
    local base_seq  = 0
    local regions   = {}   -- sync_id -> region object
    local self      = { _map = map, _transport = transport, _destroyed = false }
    local pending_chunks = {}
    local expected_total = nil

    -- ── Rebuild the SpatialMap from local regions ────────────────────────

    local function rebuild_map()
        map:clear()
        for _, region in pairs(regions) do
            map:addRegion(region)
        end
    end

    -- ── Snapshot handler ────────────────────────────────────────────────

    transport:on('snapshot', function(payload)
        local idx   = payload.chunk_idx
        local total = payload.total_chunks
        local seq   = payload.seq

        if idx == 1 then
            regions = {}
            map:clear()
            pending_chunks = {}
            expected_total = total
        end

        pending_chunks[idx] = payload.regions

        local received = 0
        for _ in pairs(pending_chunks) do received = received + 1 end
        if received == expected_total then
            for i = 1, expected_total do
                local items = pending_chunks[i]
                if items then
                    for _, item in ipairs(items) do
                        local region = deserialize_region(item.region)
                        region.sync_id = item.id
                        regions[item.id] = region
                    end
                end
            end
            rebuild_map()
            base_seq = seq
            pending_chunks = {}
            expected_total = nil
        end
    end)

    -- ── Delta handler ───────────────────────────────────────────────────

    transport:on('delta', function(ops)
        local dirty = false
        for _, op in ipairs(ops) do
            if op.seq and op.seq <= base_seq then
                goto continue
            end

            if op.action == 'add' then
                local region = deserialize_region(op.region)
                region.sync_id = op.id
                regions[op.id] = region
                dirty = true
            elseif op.action == 'remove' then
                if regions[op.id] then
                    regions[op.id] = nil
                    dirty = true
                end
            end

            ::continue::
        end

        if dirty then
            rebuild_map()
        end
    end)

    -- ── Clear handler ───────────────────────────────────────────────────

    transport:on('clear', function()
        regions = {}
        map:clear()
        base_seq = 0
    end)

    -- ── Read API ────────────────────────────────────────────────────────

    function self:query(px, py)
        return map:query(px, py)
    end

    function self:destroy()
        if self._destroyed then return end
        self._destroyed = true
        regions = {}
        map:clear()
        transport:destroy()
    end

    -- ── Request initial sync ────────────────────────────────────────────

    transport:emitServer('request_sync')

    return self
end

-- ═══════════════════════════════════════════════════════════════════════════
-- Module export
-- ═══════════════════════════════════════════════════════════════════════════

local function SyncMap(channel, opts)
    if IS_SERVER then
        return createServer(channel, opts)
    else
        return createClient(channel)
    end
end

local module = { SyncMap = SyncMap }
setmetatable(module, { __call = function(self) return self.SyncMap end })
return module
