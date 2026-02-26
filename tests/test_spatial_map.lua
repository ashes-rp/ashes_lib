local lu = require('luaunit')

local mod = dofile('modules/spatial/spatial_map.lua')
local SpatialMap, Rectangle, Polygon = mod()

-- ── Rectangle Tests ─────────────────────────────────────────────────────────

TestRectangle = {}

function TestRectangle:test_axis_aligned_contains_center()
    local r = Rectangle(100, 100, 50, 25)
    lu.assertTrue(r:contains(100, 100))
end

function TestRectangle:test_axis_aligned_contains_inside()
    local r = Rectangle(100, 100, 50, 25)
    lu.assertTrue(r:contains(120, 110))
    lu.assertTrue(r:contains(80, 90))
end

function TestRectangle:test_axis_aligned_contains_edge()
    local r = Rectangle(100, 100, 50, 25)
    lu.assertTrue(r:contains(150, 100))  -- right edge
    lu.assertTrue(r:contains(50, 100))   -- left edge
    lu.assertTrue(r:contains(100, 125))  -- top edge
    lu.assertTrue(r:contains(100, 75))   -- bottom edge
end

function TestRectangle:test_axis_aligned_outside()
    local r = Rectangle(100, 100, 50, 25)
    lu.assertFalse(r:contains(151, 100))
    lu.assertFalse(r:contains(100, 126))
    lu.assertFalse(r:contains(200, 200))
end

function TestRectangle:test_rotated_45_degrees()
    local r = Rectangle(0, 0, 10, 10, math.rad(45))
    -- Point along the rotated diagonal should be inside
    lu.assertTrue(r:contains(0, 0))
    -- A point that would be inside axis-aligned but outside rotated
    lu.assertFalse(r:contains(10, 10))
    -- Point along the 45° rotated axis
    local d = 10 * math.cos(math.rad(45))
    lu.assertTrue(r:contains(d, d - 0.01))
end

function TestRectangle:test_rotated_90_degrees()
    -- 90° rotation swaps width/height effectively
    local r = Rectangle(0, 0, 20, 5, math.rad(90))
    -- After 90° rotation, half_w=20 is now along Y, half_h=5 along X
    lu.assertTrue(r:contains(0, 15))
    lu.assertTrue(r:contains(4, 0))
    lu.assertFalse(r:contains(6, 0))   -- outside rotated half_h
    lu.assertFalse(r:contains(0, 21))  -- outside rotated half_w
end

function TestRectangle:test_constructor_callable()
    local r = Rectangle(0, 0, 10, 10)
    lu.assertNotNil(r)
    lu.assertEquals(r.cx, 0)
    lu.assertEquals(r.cy, 0)
end

function TestRectangle:test_default_angle_zero()
    local r = Rectangle(0, 0, 10, 10)
    lu.assertEquals(r.angle, 0)
end

function TestRectangle:test_aabb_axis_aligned()
    local r = Rectangle(100, 100, 50, 25)
    lu.assertAlmostEquals(r.aabb_min_x, 50, 1e-10)
    lu.assertAlmostEquals(r.aabb_max_x, 150, 1e-10)
    lu.assertAlmostEquals(r.aabb_min_y, 75, 1e-10)
    lu.assertAlmostEquals(r.aabb_max_y, 125, 1e-10)
end

function TestRectangle:test_aabb_rotated_square()
    -- A square rotated 45° should have a larger AABB than axis-aligned
    local r0 = Rectangle(0, 0, 10, 10, 0)
    local r45 = Rectangle(0, 0, 10, 10, math.rad(45))
    lu.assertTrue(r45.aabb_max_x > r0.aabb_max_x)
end

-- ── Polygon Tests ───────────────────────────────────────────────────────────

TestPolygon = {}

function TestPolygon:test_square_contains_center()
    local p = Polygon({{0,0}, {100,0}, {100,100}, {0,100}})
    lu.assertTrue(p:contains(50, 50))
end

function TestPolygon:test_square_contains_inside()
    local p = Polygon({{0,0}, {100,0}, {100,100}, {0,100}})
    lu.assertTrue(p:contains(1, 1))
    lu.assertTrue(p:contains(99, 99))
end

function TestPolygon:test_square_outside()
    local p = Polygon({{0,0}, {100,0}, {100,100}, {0,100}})
    lu.assertFalse(p:contains(-1, 50))
    lu.assertFalse(p:contains(101, 50))
    lu.assertFalse(p:contains(50, -1))
    lu.assertFalse(p:contains(50, 101))
end

function TestPolygon:test_triangle()
    local p = Polygon({{0,0}, {100,0}, {50,100}})
    lu.assertTrue(p:contains(50, 10))   -- inside
    lu.assertFalse(p:contains(5, 90))   -- outside (left of triangle slope)
end

function TestPolygon:test_concave_polygon()
    -- L-shaped polygon
    local p = Polygon({{0,0}, {100,0}, {100,50}, {50,50}, {50,100}, {0,100}})
    lu.assertTrue(p:contains(25, 75))   -- in the lower-left arm
    lu.assertTrue(p:contains(75, 25))   -- in the upper-right arm
    lu.assertFalse(p:contains(75, 75))  -- in the concavity
end

function TestPolygon:test_minimum_vertices()
    -- Exactly 3 vertices (triangle) should work
    local p = Polygon({{0,0}, {10,0}, {5,10}})
    lu.assertNotNil(p)
end

function TestPolygon:test_too_few_vertices()
    lu.assertErrorMsgContains("at least 3", function()
        Polygon({{0,0}, {10,0}})
    end)
end

function TestPolygon:test_aabb_computed()
    local p = Polygon({{-10, -20}, {30, 5}, {15, 40}})
    lu.assertEquals(p.aabb_min_x, -10)
    lu.assertEquals(p.aabb_min_y, -20)
    lu.assertEquals(p.aabb_max_x, 30)
    lu.assertEquals(p.aabb_max_y, 40)
end

function TestPolygon:test_winding_order_irrelevant()
    -- CW
    local cw = Polygon({{0,0}, {100,0}, {100,100}, {0,100}})
    -- CCW
    local ccw = Polygon({{0,0}, {0,100}, {100,100}, {100,0}})
    lu.assertEquals(cw:contains(50, 50), ccw:contains(50, 50))
    lu.assertEquals(cw:contains(-1, -1), ccw:contains(-1, -1))
end

-- ── SpatialMap Tests ────────────────────────────────────────────────────────

TestSpatialMap = {}

function TestSpatialMap:test_empty_query()
    local map = SpatialMap(64)
    local hits = map:query(100, 100)
    lu.assertEquals(#hits, 0)
end

function TestSpatialMap:test_add_and_query_rectangle()
    local map = SpatialMap(64)
    local r = Rectangle(100, 100, 50, 50)
    map:addRegion(r)
    local hits = map:query(100, 100)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1], r)
end

function TestSpatialMap:test_query_outside_region()
    local map = SpatialMap(64)
    map:addRegion(Rectangle(100, 100, 10, 10))
    local hits = map:query(200, 200)
    lu.assertEquals(#hits, 0)
end

function TestSpatialMap:test_multiple_regions()
    local map = SpatialMap(64)
    local r1 = Rectangle(50, 50, 30, 30)
    local r2 = Rectangle(60, 60, 30, 30)
    map:addRegion(r1)
    map:addRegion(r2)

    -- Point inside both
    local hits = map:query(55, 55)
    lu.assertEquals(#hits, 2)
end

function TestSpatialMap:test_mixed_shapes()
    local map = SpatialMap(64)
    local r = Rectangle(50, 50, 25, 25)
    local p = Polygon({{0,0}, {100,0}, {100,100}, {0,100}})
    map:addRegion(r)
    map:addRegion(p)

    local hits = map:query(50, 50)
    lu.assertEquals(#hits, 2)
end

function TestSpatialMap:test_clear()
    local map = SpatialMap(64)
    map:addRegion(Rectangle(50, 50, 25, 25))
    map:clear()
    local hits = map:query(50, 50)
    lu.assertEquals(#hits, 0)
end

function TestSpatialMap:test_default_cell_size()
    local map = SpatialMap()
    lu.assertEquals(map.cell_size, 64)
end

function TestSpatialMap:test_custom_cell_size()
    local map = SpatialMap(128)
    lu.assertEquals(map.cell_size, 128)
end

function TestSpatialMap:test_large_region_spans_cells()
    -- Region larger than cell size should be found from multiple query positions
    local map = SpatialMap(32)
    local r = Rectangle(100, 100, 50, 50)
    map:addRegion(r)
    lu.assertEquals(#map:query(60, 60), 1)
    lu.assertEquals(#map:query(140, 140), 1)
end

function TestSpatialMap:test_polygon_in_map()
    local map = SpatialMap(64)
    local p = Polygon({{0,0}, {200,0}, {200,200}, {0,200}})
    map:addRegion(p)
    lu.assertEquals(#map:query(100, 100), 1)
    lu.assertEquals(#map:query(-10, -10), 0)
end

-- ── Module Export Tests ─────────────────────────────────────────────────────

TestSpatialMapModule = {}

function TestSpatialMapModule:test_callable_returns_three()
    local s, r, p = mod()
    lu.assertNotNil(s)
    lu.assertNotNil(r)
    lu.assertNotNil(p)
end

function TestSpatialMapModule:test_named_exports()
    lu.assertNotNil(mod.SpatialMap)
    lu.assertNotNil(mod.Rectangle)
    lu.assertNotNil(mod.Polygon)
end

