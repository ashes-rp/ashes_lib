local lu = require('luaunit')

-- ═══════════════════════════════════════════════════════════════════════════
-- Load modules (fxmock is pre-loaded by the test runner)
-- ═══════════════════════════════════════════════════════════════════════════

-- Load spatial_map (no FiveM deps)
local spatial_map_mod = dofile('modules/spatial/spatial_map.lua')
package.loaded['modules.spatial_map'] = spatial_map_mod
local _, Rectangle, Polygon = spatial_map_mod()

-- Load sync_util as server
fxmock.setServer(true)
local sync_util_server = dofile('modules/spatial/sync_util.lua')
package.loaded['modules.sync_util'] = sync_util_server

-- Load sync_map (will get IS_SERVER=true from sync_util)
local sync_map_server_mod = dofile('modules/spatial/sync_map.lua')
local SyncMapServer = sync_map_server_mod()

-- Load sync_util as client
fxmock.setServer(false)
local sync_util_client = dofile('modules/spatial/sync_util.lua')
package.loaded['modules.sync_util'] = sync_util_client

-- Load sync_map (will get IS_SERVER=false from sync_util)
local sync_map_client_mod = dofile('modules/spatial/sync_map.lua')
local SyncMapClient = sync_map_client_mod()

-- ═══════════════════════════════════════════════════════════════════════════
-- SERVER TESTS
-- ═══════════════════════════════════════════════════════════════════════════

TestSyncMapServer = {}

function TestSyncMapServer:setUp()
    fxmock.reset()
end

function TestSyncMapServer:test_add_region_returns_id()
    local map = SyncMapServer('test_add')
    local id1 = map:addRegion(Rectangle(0, 0, 10, 10))
    local id2 = map:addRegion(Rectangle(100, 100, 10, 10))
    lu.assertIsNumber(id1)
    lu.assertIsNumber(id2)
    lu.assertNotEquals(id1, id2)
    map:destroy()
end

function TestSyncMapServer:test_add_region_queryable()
    local map = SyncMapServer('test_query')
    map:addRegion(Rectangle(100, 100, 50, 50))
    local hits = map:query(100, 100)
    lu.assertEquals(#hits, 1)
    map:destroy()
end

function TestSyncMapServer:test_add_polygon_queryable()
    local map = SyncMapServer('test_poly')
    map:addRegion(Polygon({{0,0}, {200,0}, {200,200}, {0,200}}))
    local hits = map:query(100, 100)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(#map:query(300, 300), 0)
    map:destroy()
end

function TestSyncMapServer:test_remove_region()
    local map = SyncMapServer('test_remove')
    local id = map:addRegion(Rectangle(50, 50, 20, 20))
    lu.assertTrue(map:removeRegion(id))
    lu.assertEquals(#map:query(50, 50), 0)
    map:destroy()
end

function TestSyncMapServer:test_remove_nonexistent()
    local map = SyncMapServer('test_remove_bad')
    lu.assertFalse(map:removeRegion(999))
    map:destroy()
end

function TestSyncMapServer:test_remove_then_add()
    local map = SyncMapServer('test_remove_add')
    local id1 = map:addRegion(Rectangle(50, 50, 20, 20))
    map:removeRegion(id1)
    local id2 = map:addRegion(Rectangle(50, 50, 30, 30))
    lu.assertEquals(#map:query(50, 50), 1)
    lu.assertNotEquals(id1, id2)
    map:destroy()
end

function TestSyncMapServer:test_clear()
    local map = SyncMapServer('test_clear')
    map:addRegion(Rectangle(50, 50, 20, 20))
    map:addRegion(Rectangle(100, 100, 20, 20))
    map:clear()
    lu.assertEquals(#map:query(50, 50), 0)
    lu.assertEquals(#map:query(100, 100), 0)
    map:destroy()
end

function TestSyncMapServer:test_clear_emits_event()
    fxmock.reset()
    local map = SyncMapServer('test_clear_emit')
    map:addRegion(Rectangle(50, 50, 20, 20))
    fxmock.emitted_client = {}
    map:clear()
    -- Should have emitted a 'clear' event to all clients
    lu.assertTrue(#fxmock.emitted_client > 0)
    local found = false
    for _, e in ipairs(fxmock.emitted_client) do
        if e.name:match(':clear$') then found = true end
    end
    lu.assertTrue(found)
    map:destroy()
end

function TestSyncMapServer:test_snapshot_on_request()
    fxmock.reset()
    local map = SyncMapServer('test_snap')
    map:addRegion(Rectangle(10, 20, 5, 5, 0.5))
    map:addRegion(Polygon({{0,0}, {10,0}, {10,10}}))

    -- Simulate a client requesting sync
    fxmock.emitted_client = {}
    _G.source = 42
    fxmock.fire('ashes:sync:test_snap:request_sync')

    -- Should have emitted snapshot chunk(s) to client 42
    lu.assertTrue(#fxmock.emitted_client > 0)
    local snapshot_payload = fxmock.emitted_client[1].args[1]
    lu.assertNotNil(snapshot_payload)
    lu.assertNotNil(snapshot_payload.seq)
    lu.assertNotNil(snapshot_payload.regions)
    lu.assertEquals(snapshot_payload.chunk_idx, 1)
    lu.assertEquals(#snapshot_payload.regions, 2)

    -- Verify serialization of rectangle
    local regions = snapshot_payload.regions
    local rect_found, poly_found = false, false
    for _, item in ipairs(regions) do
        if item.region.type == 'rect' then
            rect_found = true
            lu.assertEquals(item.region.cx, 10)
            lu.assertEquals(item.region.cy, 20)
            lu.assertEquals(item.region.half_w, 5)
            lu.assertEquals(item.region.half_h, 5)
            lu.assertAlmostEquals(item.region.angle, 0.5, 1e-10)
        elseif item.region.type == 'poly' then
            poly_found = true
            lu.assertEquals(#item.region.verts, 3)
        end
    end
    lu.assertTrue(rect_found)
    lu.assertTrue(poly_found)
    map:destroy()
end

function TestSyncMapServer:test_empty_snapshot()
    fxmock.reset()
    local map = SyncMapServer('test_empty_snap')
    fxmock.emitted_client = {}
    _G.source = 1
    fxmock.fire('ashes:sync:test_empty_snap:request_sync')
    lu.assertTrue(#fxmock.emitted_client > 0)
    local payload = fxmock.emitted_client[1].args[1]
    lu.assertEquals(#payload.regions, 0)
    map:destroy()
end

function TestSyncMapServer:test_destroy_idempotent()
    local map = SyncMapServer('test_destroy')
    map:destroy()
    map:destroy()  -- should not error
end

-- ═══════════════════════════════════════════════════════════════════════════
-- CLIENT TESTS
-- ═══════════════════════════════════════════════════════════════════════════

TestSyncMapClient = {}

function TestSyncMapClient:setUp()
    fxmock.reset()
end

-- Helper: create client and return it along with the event prefix
local function make_map_client(channel)
    local client = SyncMapClient(channel)
    local prefix = 'ashes:sync:' .. channel .. ':'
    return client, prefix
end

function TestSyncMapClient:test_empty_query()
    local client = make_map_client('cli_empty')
    lu.assertEquals(#client:query(0, 0), 0)
    client:destroy()
end

function TestSyncMapClient:test_snapshot_single_chunk()
    local client, prefix = make_map_client('cli_snap')

    -- Simulate server sending a single-chunk snapshot with a rectangle
    fxmock.fire(prefix .. 'snapshot', {
        seq = 5,
        chunk_idx = 1,
        total_chunks = 1,
        regions = {
            { id = 1, region = { type = 'rect', cx = 100, cy = 100, half_w = 50, half_h = 50, angle = 0 } },
            { id = 2, region = { type = 'poly', verts = {{0,0}, {200,0}, {200,200}, {0,200}} } },
        },
    })

    -- Client should now be able to query
    local hits = client:query(100, 100)
    lu.assertEquals(#hits, 2)

    -- Outside both regions
    lu.assertEquals(#client:query(300, 300), 0)
    client:destroy()
end

function TestSyncMapClient:test_snapshot_multi_chunk()
    local client, prefix = make_map_client('cli_multi')

    -- Chunk 1 of 2
    fxmock.fire(prefix .. 'snapshot', {
        seq = 10,
        chunk_idx = 1,
        total_chunks = 2,
        regions = {
            { id = 1, region = { type = 'rect', cx = 50, cy = 50, half_w = 20, half_h = 20, angle = 0 } },
        },
    })

    -- After first chunk, should not yet be queryable (waiting for chunk 2)
    lu.assertEquals(#client:query(50, 50), 0)

    -- Chunk 2 of 2
    fxmock.fire(prefix .. 'snapshot', {
        seq = 10,
        chunk_idx = 2,
        total_chunks = 2,
        regions = {
            { id = 2, region = { type = 'rect', cx = 200, cy = 200, half_w = 20, half_h = 20, angle = 0 } },
        },
    })

    -- Now both should be queryable
    lu.assertEquals(#client:query(50, 50), 1)
    lu.assertEquals(#client:query(200, 200), 1)
    client:destroy()
end

function TestSyncMapClient:test_delta_add()
    local client, prefix = make_map_client('cli_delta_add')

    -- Start with empty snapshot
    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1, regions = {},
    })

    -- Apply a delta adding a region
    fxmock.fire(prefix .. 'delta', {
        { action = 'add', id = 1, region = { type = 'rect', cx = 50, cy = 50, half_w = 10, half_h = 10, angle = 0 }, seq = 1 },
    })

    lu.assertEquals(#client:query(50, 50), 1)
    client:destroy()
end

function TestSyncMapClient:test_delta_remove()
    local client, prefix = make_map_client('cli_delta_rm')

    -- Snapshot with one region
    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1,
        regions = {
            { id = 1, region = { type = 'rect', cx = 50, cy = 50, half_w = 10, half_h = 10, angle = 0 } },
        },
    })
    lu.assertEquals(#client:query(50, 50), 1)

    -- Remove it via delta
    fxmock.fire(prefix .. 'delta', {
        { action = 'remove', id = 1, seq = 1 },
    })

    lu.assertEquals(#client:query(50, 50), 0)
    client:destroy()
end

function TestSyncMapClient:test_stale_delta_filtered()
    local client, prefix = make_map_client('cli_stale')

    -- Snapshot at seq=5
    fxmock.fire(prefix .. 'snapshot', {
        seq = 5, chunk_idx = 1, total_chunks = 1,
        regions = {},
    })

    -- Delta with seq <= 5 should be ignored
    fxmock.fire(prefix .. 'delta', {
        { action = 'add', id = 1, region = { type = 'rect', cx = 50, cy = 50, half_w = 10, half_h = 10, angle = 0 }, seq = 3 },
    })
    lu.assertEquals(#client:query(50, 50), 0)

    -- Delta with seq=5 (equal) should also be ignored
    fxmock.fire(prefix .. 'delta', {
        { action = 'add', id = 2, region = { type = 'rect', cx = 50, cy = 50, half_w = 10, half_h = 10, angle = 0 }, seq = 5 },
    })
    lu.assertEquals(#client:query(50, 50), 0)

    -- Delta with seq=6 should apply
    fxmock.fire(prefix .. 'delta', {
        { action = 'add', id = 3, region = { type = 'rect', cx = 50, cy = 50, half_w = 10, half_h = 10, angle = 0 }, seq = 6 },
    })
    lu.assertEquals(#client:query(50, 50), 1)
    client:destroy()
end

function TestSyncMapClient:test_clear_event()
    local client, prefix = make_map_client('cli_clear')

    -- Populate
    fxmock.fire(prefix .. 'snapshot', {
        seq = 5, chunk_idx = 1, total_chunks = 1,
        regions = {
            { id = 1, region = { type = 'rect', cx = 50, cy = 50, half_w = 20, half_h = 20, angle = 0 } },
        },
    })
    lu.assertEquals(#client:query(50, 50), 1)

    -- Clear
    fxmock.fire(prefix .. 'clear')
    lu.assertEquals(#client:query(50, 50), 0)
    client:destroy()
end

function TestSyncMapClient:test_snapshot_replaces_old_data()
    local client, prefix = make_map_client('cli_replace')

    -- First snapshot
    fxmock.fire(prefix .. 'snapshot', {
        seq = 1, chunk_idx = 1, total_chunks = 1,
        regions = {
            { id = 1, region = { type = 'rect', cx = 50, cy = 50, half_w = 20, half_h = 20, angle = 0 } },
        },
    })
    lu.assertEquals(#client:query(50, 50), 1)

    -- New snapshot with different data
    fxmock.fire(prefix .. 'snapshot', {
        seq = 10, chunk_idx = 1, total_chunks = 1,
        regions = {
            { id = 5, region = { type = 'rect', cx = 300, cy = 300, half_w = 10, half_h = 10, angle = 0 } },
        },
    })
    lu.assertEquals(#client:query(50, 50), 0)
    lu.assertEquals(#client:query(300, 300), 1)
    client:destroy()
end

function TestSyncMapClient:test_destroy_clears_and_is_idempotent()
    local client, prefix = make_map_client('cli_destroy')
    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1,
        regions = {
            { id = 1, region = { type = 'rect', cx = 50, cy = 50, half_w = 20, half_h = 20, angle = 0 } },
        },
    })
    client:destroy()
    client:destroy()  -- idempotent
end

-- ═══════════════════════════════════════════════════════════════════════════
-- INTEGRATION: Server → Client flow
-- ═══════════════════════════════════════════════════════════════════════════

TestSyncMapIntegration = {}

function TestSyncMapIntegration:test_server_snapshot_feeds_client()
    fxmock.reset()

    -- Create server and add regions
    local server = SyncMapServer('integ')
    server:addRegion(Rectangle(100, 100, 25, 25, 0))
    server:addRegion(Polygon({{0,0}, {50,0}, {50,50}, {0,50}}))

    -- Simulate client request, capture emissions
    fxmock.emitted_client = {}
    _G.source = 7
    fxmock.fire('ashes:sync:integ:request_sync')

    -- Create client and replay captured snapshot to it
    local client, prefix = make_map_client('integ')
    for _, e in ipairs(fxmock.emitted_client) do
        if e.name:match(':snapshot$') then
            fxmock.fire(prefix .. 'snapshot', table.unpack(e.args))
        end
    end

    -- Client should see the same regions as server
    lu.assertEquals(#client:query(100, 100), 1)
    lu.assertEquals(#client:query(25, 25), 1)
    lu.assertEquals(#client:query(200, 200), 0)

    server:destroy()
    client:destroy()
end
