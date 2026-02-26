--[[
  spatial_grid.lua — 3D spatial hash grid for discrete point storage and
  proximity queries.

  Stores individual 3D points with arbitrary payloads and supports radius-based
  lookups. Designed for entities that are frequently added, removed, and moved
  (weed plants, interaction markers, spike strips, item pickups, etc.).

  Usage:
    local SpatialGrid = require("modules.spatial_grid")()

    local grid = SpatialGrid(128)          -- cell_size (default 128)
    local h1 = grid:insert(100, 200, 50, { type = "plant", strain = "og" })
    local h2 = grid:insert(110, 210, 52, { type = "plant", strain = "kush" })

    local nearby = grid:query(105, 205, 51, 20)   -- all within radius 20
    local data, dist_sq, x, y, z = grid:nearest(105, 205, 51, 50)

    grid:update(h1, 101, 201, 50)          -- move point, keeps handle & payload
    grid:remove(h2)
]]

local math_floor = math.floor

-- SpatialGrid -----------------------------------------------------------------

local SpatialGrid = {}
SpatialGrid.__index = SpatialGrid

--- Deterministic cell key from 3D grid coordinates.
-- Packs three 20-bit fields into a single Lua 5.4 integer.
local function cell_key(gx, gy, gz)
    return (gx * 0x100000 + gy) * 0x100000 + gz
end

--- Create a new 3D spatial grid.
-- @param cell_size  Grid cell size (default 128)
function SpatialGrid.new(cell_size)
    cell_size = cell_size or 128
    return setmetatable({
        cell_size = cell_size,
        inv_cell  = 1 / cell_size,
        cells     = {},   -- cell_key -> { [handle] = point, ... }
        points    = {},   -- handle  -> point
        next_id   = 1,
        size      = 0,
    }, SpatialGrid)
end

--- Insert a point with an arbitrary data payload.
-- @return handle (int) used for remove/update
function SpatialGrid:insert(x, y, z, data)
    local inv = self.inv_cell
    local gx = math_floor(x * inv)
    local gy = math_floor(y * inv)
    local gz = math_floor(z * inv)

    local id = self.next_id
    self.next_id = id + 1

    local point = { id = id, x = x, y = y, z = z, gx = gx, gy = gy, gz = gz, data = data }

    self.points[id] = point

    local k = cell_key(gx, gy, gz)
    local bucket = self.cells[k]
    if not bucket then
        bucket = {}
        self.cells[k] = bucket
    end
    bucket[id] = point

    self.size = self.size + 1
    return id
end

--- Remove a point by handle.
-- @return true if removed, false if handle not found
function SpatialGrid:remove(handle)
    local point = self.points[handle]
    if not point then return false end

    self.points[handle] = nil

    local k = cell_key(point.gx, point.gy, point.gz)
    local bucket = self.cells[k]
    if bucket then
        bucket[handle] = nil
        if next(bucket) == nil then
            self.cells[k] = nil
        end
    end

    self.size = self.size - 1
    return true
end

--- Move a point to a new position, preserving its handle and data payload.
-- Skips re-bucketing when the grid cell hasn't changed.
-- @return true if updated, false if handle not found
function SpatialGrid:update(handle, x, y, z)
    local point = self.points[handle]
    if not point then return false end

    local inv = self.inv_cell
    local gx = math_floor(x * inv)
    local gy = math_floor(y * inv)
    local gz = math_floor(z * inv)

    if gx ~= point.gx or gy ~= point.gy or gz ~= point.gz then
        -- Cell changed — remove from old bucket, insert into new one.
        local old_k = cell_key(point.gx, point.gy, point.gz)
        local old_bucket = self.cells[old_k]
        if old_bucket then
            old_bucket[handle] = nil
            if next(old_bucket) == nil then
                self.cells[old_k] = nil
            end
        end

        point.gx = gx
        point.gy = gy
        point.gz = gz

        local new_k = cell_key(gx, gy, gz)
        local new_bucket = self.cells[new_k]
        if not new_bucket then
            new_bucket = {}
            self.cells[new_k] = new_bucket
        end
        new_bucket[handle] = point
    end

    point.x = x
    point.y = y
    point.z = z
    return true
end

--- Find all points within the given radius of a position.
-- @return array of { data, dist_sq, x, y, z }
function SpatialGrid:query(px, py, pz, radius)
    local inv = self.inv_cell
    local radius_sq = radius * radius

    local min_gx = math_floor((px - radius) * inv)
    local min_gy = math_floor((py - radius) * inv)
    local min_gz = math_floor((pz - radius) * inv)
    local max_gx = math_floor((px + radius) * inv)
    local max_gy = math_floor((py + radius) * inv)
    local max_gz = math_floor((pz + radius) * inv)

    local cells = self.cells
    local results = {}
    local n = 0

    for gx = min_gx, max_gx do
        for gy = min_gy, max_gy do
            for gz = min_gz, max_gz do
                local bucket = cells[cell_key(gx, gy, gz)]
                if bucket then
                    for _, point in pairs(bucket) do
                        local dx = point.x - px
                        local dy = point.y - py
                        local dz = point.z - pz
                        local dist_sq = dx * dx + dy * dy + dz * dz
                        if dist_sq <= radius_sq then
                            n = n + 1
                            results[n] = {
                                data    = point.data,
                                dist_sq = dist_sq,
                                x       = point.x,
                                y       = point.y,
                                z       = point.z,
                            }
                        end
                    end
                end
            end
        end
    end

    return results
end

--- Find the single nearest point within the given radius.
-- @return data, dist_sq, x, y, z  or nil if nothing found
function SpatialGrid:nearest(px, py, pz, radius)
    local inv = self.inv_cell
    local best_sq = radius * radius
    local best_point = nil

    local min_gx = math_floor((px - radius) * inv)
    local min_gy = math_floor((py - radius) * inv)
    local min_gz = math_floor((pz - radius) * inv)
    local max_gx = math_floor((px + radius) * inv)
    local max_gy = math_floor((py + radius) * inv)
    local max_gz = math_floor((pz + radius) * inv)

    local cells = self.cells
    for gx = min_gx, max_gx do
        for gy = min_gy, max_gy do
            for gz = min_gz, max_gz do
                local bucket = cells[cell_key(gx, gy, gz)]
                if bucket then
                    for _, point in pairs(bucket) do
                        local dx = point.x - px
                        local dy = point.y - py
                        local dz = point.z - pz
                        local dist_sq = dx * dx + dy * dy + dz * dz
                        if dist_sq <= best_sq then
                            best_sq = dist_sq
                            best_point = point
                        end
                    end
                end
            end
        end
    end

    if best_point then
        return best_point.data, best_sq, best_point.x, best_point.y, best_point.z
    end
    return nil
end

--- Remove all points from the grid.
function SpatialGrid:clear()
    self.cells  = {}
    self.points = {}
    self.size   = 0
end

--- Return the total number of stored points (O(1)).
function SpatialGrid:count()
    return self.size
end

-- Make SpatialGrid callable as a constructor: SpatialGrid(cell_size)
setmetatable(SpatialGrid, { __call = function(_, ...) return SpatialGrid.new(...) end })

-- Module exports ----------------------------------------------------------------
-- local SpatialGrid = require("modules.spatial_grid")()
local module = { SpatialGrid = SpatialGrid }
setmetatable(module, { __call = function(self) return self.SpatialGrid end })
return module
