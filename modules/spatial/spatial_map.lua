--[[
  spatial_map.lua — 2D spatial hash grid with shape-based region lookups.

  Supports two shape types:
    Rectangle  — oriented bounding box (center, half-extents, rotation)
    Polygon    — arbitrary simple polygon (3+ vertices, ray casting)

  Usage:
    local SpatialMap, Rectangle, Polygon = require("spatial_map")()

    local map = SpatialMap(50)
    map:addRegion(Rectangle(100, 200, 25, 10, math.rad(45)))
    map:addRegion(Polygon({ {0,0}, {100,0}, {100,100}, {0,100} }))

    local hits = map:query(110, 205)
]]

local math_abs   = math.abs
local math_floor = math.floor
local math_cos   = math.cos
local math_sin   = math.sin
local math_huge  = math.huge

-- Rectangle (Oriented Bounding Box) -------------------------------------------

local Rectangle = {}
Rectangle.__index = Rectangle

--- Create an oriented rectangular region.
-- @param cx      Center X
-- @param cy      Center Y
-- @param half_w  Half-width  (extent along local X before rotation)
-- @param half_h  Half-height (extent along local Y before rotation)
-- @param angle   Rotation in radians (default 0)
function Rectangle.new(cx, cy, half_w, half_h, angle)
    angle = angle or 0
    local cos_a = math_cos(angle)
    local sin_a = math_sin(angle)

    -- Precompute the axis-aligned bounding box of the rotated rectangle.
    local abs_cos = math_abs(cos_a)
    local abs_sin = math_abs(sin_a)
    local aabb_hw = half_w * abs_cos + half_h * abs_sin
    local aabb_hh = half_w * abs_sin + half_h * abs_cos

    return setmetatable({
        cx = cx, cy = cy,
        half_w = half_w, half_h = half_h,
        angle = angle,
        cos_a = cos_a, sin_a = sin_a,
        -- AABB bounds
        aabb_min_x = cx - aabb_hw,
        aabb_min_y = cy - aabb_hh,
        aabb_max_x = cx + aabb_hw,
        aabb_max_y = cy + aabb_hh,
    }, Rectangle)
end

--- Test whether a world-space point lies inside this OBB.
function Rectangle:contains(px, py)
    -- Translate point into the region's local origin.
    local dx = px - self.cx
    local dy = py - self.cy
    -- Unrotate (inverse rotation = transpose of rotation matrix).
    local local_x = dx * self.cos_a + dy * self.sin_a
    local local_y = -dx * self.sin_a + dy * self.cos_a
    -- Check against half-extents.
    return math_abs(local_x) <= self.half_w and math_abs(local_y) <= self.half_h
end

-- Make Rectangle callable as a constructor: Rectangle(cx, cy, ...)
setmetatable(Rectangle, { __call = function(_, ...) return Rectangle.new(...) end })

-- Polygon (arbitrary simple polygon) ------------------------------------------

local Polygon = {}
Polygon.__index = Polygon

--- Create a polygon region from an ordered list of vertices.
-- @param vertices  Array of {x, y} pairs, e.g. { {0,0}, {10,0}, {10,10} }
--                  Must have at least 3 vertices. Winding order does not matter.
function Polygon.new(vertices)
    assert(#vertices >= 3, "Polygon requires at least 3 vertices")

    -- Precompute AABB for spatial hash insertion.
    local min_x, min_y =  math_huge,  math_huge
    local max_x, max_y = -math_huge, -math_huge

    for i = 1, #vertices do
        local x, y = vertices[i][1], vertices[i][2]
        if x < min_x then min_x = x end
        if y < min_y then min_y = y end
        if x > max_x then max_x = x end
        if y > max_y then max_y = y end
    end

    return setmetatable({
        verts = vertices,
        n     = #vertices,
        -- AABB bounds (same field names as Rectangle for SpatialMap compatibility)
        aabb_min_x = min_x,
        aabb_min_y = min_y,
        aabb_max_x = max_x,
        aabb_max_y = max_y,
    }, Polygon)
end

--- Test whether a point lies inside this polygon using ray casting.
-- Casts a horizontal ray in the +X direction from (px, py) and counts
-- edge crossings. Odd count = inside.
function Polygon:contains(px, py)
    local verts = self.verts
    local n = self.n
    local inside = false

    -- Walk edges: vertex j -> vertex i
    local j = n
    for i = 1, n do
        local xi, yi = verts[i][1], verts[i][2]
        local xj, yj = verts[j][1], verts[j][2]

        -- Does the edge straddle the horizontal ray at py?
        if (yi > py) ~= (yj > py) then
            -- Compute the X coordinate where the edge crosses y = py.
            local cross_x = xi + (py - yi) / (yj - yi) * (xj - xi)
            if px < cross_x then
                inside = not inside
            end
        end

        j = i
    end

    return inside
end

-- Make Polygon callable as a constructor: Polygon({ {x,y}, ... })
setmetatable(Polygon, { __call = function(_, ...) return Polygon.new(...) end })

-- SpatialMap (spatial hash grid) ------------------------------------------------

local SpatialMap = {}
SpatialMap.__index = SpatialMap

--- Create a new spatial map.
-- @param cell_size  Grid cell size (default 64)
function SpatialMap.new(cell_size)
    cell_size = cell_size or 64
    return setmetatable({
        cell_size = cell_size,
        inv_cell  = 1 / cell_size,
        cells     = {},   -- key -> { region, ... }
    }, SpatialMap)
end

-- Internal: deterministic cell key from grid coordinates.
local function cell_key(gx, gy)
    return gx * 0x100000 + gy   -- works for grids up to ~1M cells per axis
end

--- Insert a region (Rectangle or Polygon) into the grid.
function SpatialMap:addRegion(region)
    local inv = self.inv_cell
    local min_gx = math_floor(region.aabb_min_x * inv)
    local min_gy = math_floor(region.aabb_min_y * inv)
    local max_gx = math_floor(region.aabb_max_x * inv)
    local max_gy = math_floor(region.aabb_max_y * inv)

    local cells = self.cells
    for gx = min_gx, max_gx do
        for gy = min_gy, max_gy do
            local k = cell_key(gx, gy)
            local bucket = cells[k]
            if not bucket then
                bucket = {}
                cells[k] = bucket
            end
            bucket[#bucket + 1] = region
        end
    end
end

--- Query all regions that contain the given point.
-- @return A list (numerically indexed table) of matching region objects.
function SpatialMap:query(px, py)
    local gx = math_floor(px * self.inv_cell)
    local gy = math_floor(py * self.inv_cell)
    local bucket = self.cells[cell_key(gx, gy)]
    if not bucket then return {} end

    local results = {}
    for i = 1, #bucket do
        if bucket[i]:contains(px, py) then
            results[#results + 1] = bucket[i]
        end
    end
    return results
end

--- Remove all regions from the grid.
function SpatialMap:clear()
    self.cells = {}
end

-- Make SpatialMap callable as a constructor: SpatialMap(cell_size)
setmetatable(SpatialMap, { __call = function(_, ...) return SpatialMap.new(...) end })

-- Module exports ----------------------------------------------------------------
-- local SpatialMap, Rectangle, Polygon = require("spatial_map")()
local module = { SpatialMap = SpatialMap, Rectangle = Rectangle, Polygon = Polygon }
setmetatable(module, { __call = function(self) return self.SpatialMap, self.Rectangle, self.Polygon end })
return module
