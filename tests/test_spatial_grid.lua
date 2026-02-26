local lu = require('luaunit')

local mod = dofile('modules/spatial/spatial_grid.lua')
local SpatialGrid = mod()

-- ── Construction ────────────────────────────────────────────────────────────

TestSpatialGridConstruction = {}

function TestSpatialGridConstruction:test_default_cell_size()
    local grid = SpatialGrid()
    lu.assertEquals(grid.cell_size, 128)
end

function TestSpatialGridConstruction:test_custom_cell_size()
    local grid = SpatialGrid(64)
    lu.assertEquals(grid.cell_size, 64)
end

function TestSpatialGridConstruction:test_starts_empty()
    local grid = SpatialGrid()
    lu.assertEquals(grid:count(), 0)
end

-- ── Insert / Remove ─────────────────────────────────────────────────────────

TestSpatialGridInsertRemove = {}

function TestSpatialGridInsertRemove:test_insert_returns_handle()
    local grid = SpatialGrid()
    local h = grid:insert(0, 0, 0, "test")
    lu.assertIsNumber(h)
end

function TestSpatialGridInsertRemove:test_insert_increments_count()
    local grid = SpatialGrid()
    grid:insert(0, 0, 0, "a")
    grid:insert(10, 10, 10, "b")
    lu.assertEquals(grid:count(), 2)
end

function TestSpatialGridInsertRemove:test_handles_are_unique()
    local grid = SpatialGrid()
    local h1 = grid:insert(0, 0, 0, "a")
    local h2 = grid:insert(0, 0, 0, "b")
    lu.assertNotEquals(h1, h2)
end

function TestSpatialGridInsertRemove:test_remove_valid_handle()
    local grid = SpatialGrid()
    local h = grid:insert(0, 0, 0, "test")
    lu.assertTrue(grid:remove(h))
    lu.assertEquals(grid:count(), 0)
end

function TestSpatialGridInsertRemove:test_remove_invalid_handle()
    local grid = SpatialGrid()
    lu.assertFalse(grid:remove(999))
end

function TestSpatialGridInsertRemove:test_double_remove()
    local grid = SpatialGrid()
    local h = grid:insert(0, 0, 0, "test")
    lu.assertTrue(grid:remove(h))
    lu.assertFalse(grid:remove(h))
end

function TestSpatialGridInsertRemove:test_remove_one_of_many()
    local grid = SpatialGrid()
    local h1 = grid:insert(0, 0, 0, "a")
    grid:insert(10, 10, 10, "b")
    grid:remove(h1)
    lu.assertEquals(grid:count(), 1)
end

-- ── Update ──────────────────────────────────────────────────────────────────

TestSpatialGridUpdate = {}

function TestSpatialGridUpdate:test_update_valid_handle()
    local grid = SpatialGrid()
    local h = grid:insert(0, 0, 0, "test")
    lu.assertTrue(grid:update(h, 50, 50, 50))
end

function TestSpatialGridUpdate:test_update_invalid_handle()
    local grid = SpatialGrid()
    lu.assertFalse(grid:update(999, 0, 0, 0))
end

function TestSpatialGridUpdate:test_update_moves_point()
    local grid = SpatialGrid(64)
    local h = grid:insert(0, 0, 0, "mover")
    grid:update(h, 500, 500, 500)

    -- Should not be found at old position
    local old = grid:query(0, 0, 0, 10)
    lu.assertEquals(#old, 0)

    -- Should be found at new position
    local new = grid:query(500, 500, 500, 10)
    lu.assertEquals(#new, 1)
    lu.assertEquals(new[1].data, "mover")
end

function TestSpatialGridUpdate:test_update_same_cell()
    -- Moving within the same cell should still update coordinates
    local grid = SpatialGrid(1000)
    local h = grid:insert(10, 10, 10, "test")
    grid:update(h, 15, 15, 15)
    local hits = grid:query(15, 15, 15, 1)
    lu.assertEquals(#hits, 1)
end

function TestSpatialGridUpdate:test_update_preserves_data()
    local grid = SpatialGrid()
    local payload = { type = "plant", strain = "og" }
    local h = grid:insert(0, 0, 0, payload)
    grid:update(h, 100, 100, 100)
    local hits = grid:query(100, 100, 100, 10)
    lu.assertEquals(hits[1].data, payload)
end

-- ── Query ───────────────────────────────────────────────────────────────────

TestSpatialGridQuery = {}

function TestSpatialGridQuery:test_query_empty_grid()
    local grid = SpatialGrid()
    local hits = grid:query(0, 0, 0, 100)
    lu.assertEquals(#hits, 0)
end

function TestSpatialGridQuery:test_query_finds_point_in_range()
    local grid = SpatialGrid()
    grid:insert(10, 10, 10, "nearby")
    local hits = grid:query(0, 0, 0, 20)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1].data, "nearby")
end

function TestSpatialGridQuery:test_query_excludes_out_of_range()
    local grid = SpatialGrid()
    grid:insert(100, 100, 100, "far")
    local hits = grid:query(0, 0, 0, 10)
    lu.assertEquals(#hits, 0)
end

function TestSpatialGridQuery:test_query_returns_distance_squared()
    local grid = SpatialGrid()
    grid:insert(3, 4, 0, "test")
    local hits = grid:query(0, 0, 0, 10)
    lu.assertEquals(#hits, 1)
    lu.assertAlmostEquals(hits[1].dist_sq, 25, 1e-10)  -- 3² + 4² = 25
end

function TestSpatialGridQuery:test_query_returns_coordinates()
    local grid = SpatialGrid()
    grid:insert(10, 20, 30, "test")
    local hits = grid:query(10, 20, 30, 1)
    lu.assertEquals(hits[1].x, 10)
    lu.assertEquals(hits[1].y, 20)
    lu.assertEquals(hits[1].z, 30)
end

function TestSpatialGridQuery:test_query_multiple_results()
    local grid = SpatialGrid()
    grid:insert(1, 0, 0, "a")
    grid:insert(2, 0, 0, "b")
    grid:insert(3, 0, 0, "c")
    grid:insert(1000, 0, 0, "far")
    local hits = grid:query(0, 0, 0, 5)
    lu.assertEquals(#hits, 3)
end

function TestSpatialGridQuery:test_query_boundary_exact_radius()
    -- Point exactly at the radius should be included (<= check)
    local grid = SpatialGrid()
    grid:insert(10, 0, 0, "edge")
    local hits = grid:query(0, 0, 0, 10)
    lu.assertEquals(#hits, 1)
end

-- ── Nearest ─────────────────────────────────────────────────────────────────

TestSpatialGridNearest = {}

function TestSpatialGridNearest:test_nearest_empty()
    local grid = SpatialGrid()
    local data = grid:nearest(0, 0, 0, 100)
    lu.assertNil(data)
end

function TestSpatialGridNearest:test_nearest_single()
    local grid = SpatialGrid()
    grid:insert(5, 0, 0, "only")
    local data, dist_sq, x, y, z = grid:nearest(0, 0, 0, 10)
    lu.assertEquals(data, "only")
    lu.assertAlmostEquals(dist_sq, 25, 1e-10)
    lu.assertEquals(x, 5)
    lu.assertEquals(y, 0)
    lu.assertEquals(z, 0)
end

function TestSpatialGridNearest:test_nearest_picks_closest()
    local grid = SpatialGrid()
    grid:insert(10, 0, 0, "far")
    grid:insert(3, 0, 0, "close")
    local data = grid:nearest(0, 0, 0, 20)
    lu.assertEquals(data, "close")
end

function TestSpatialGridNearest:test_nearest_out_of_range()
    local grid = SpatialGrid()
    grid:insert(100, 0, 0, "far")
    local data = grid:nearest(0, 0, 0, 10)
    lu.assertNil(data)
end

-- ── Clear ───────────────────────────────────────────────────────────────────

TestSpatialGridClear = {}

function TestSpatialGridClear:test_clear_empties_grid()
    local grid = SpatialGrid()
    grid:insert(0, 0, 0, "a")
    grid:insert(10, 10, 10, "b")
    grid:clear()
    lu.assertEquals(grid:count(), 0)
    lu.assertEquals(#grid:query(0, 0, 0, 100), 0)
end

-- ── Cross-Cell Behavior ─────────────────────────────────────────────────────

TestSpatialGridCrossCell = {}

function TestSpatialGridCrossCell:test_query_across_cells()
    local grid = SpatialGrid(64)
    -- Place points in different cells
    grid:insert(0, 0, 0, "origin")
    grid:insert(63, 0, 0, "same_cell")
    grid:insert(65, 0, 0, "next_cell")

    -- Query from origin with radius covering both cells
    local hits = grid:query(0, 0, 0, 70)
    lu.assertEquals(#hits, 3)
end

function TestSpatialGridCrossCell:test_negative_coordinates()
    local grid = SpatialGrid(64)
    grid:insert(-100, -200, -50, "negative")
    local hits = grid:query(-100, -200, -50, 10)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1].data, "negative")
end

-- ── Module Exports ──────────────────────────────────────────────────────────

TestSpatialGridModule = {}

function TestSpatialGridModule:test_callable_returns_constructor()
    local SG = mod()
    lu.assertNotNil(SG)
    local grid = SG(64)
    lu.assertEquals(grid.cell_size, 64)
end

function TestSpatialGridModule:test_named_export()
    lu.assertNotNil(mod.SpatialGrid)
end

