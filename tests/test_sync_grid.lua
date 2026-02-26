local lu = require('luaunit')

-- ═══════════════════════════════════════════════════════════════════════════
-- Load modules (fxmock is pre-loaded by the test runner)
-- ═══════════════════════════════════════════════════════════════════════════

local spatial_grid_mod = dofile('modules/spatial/spatial_grid.lua')
package.loaded['modules.spatial_grid'] = spatial_grid_mod

-- Server variant
fxmock.setServer(true)
local sync_util_server = dofile('modules/spatial/sync_util.lua')
package.loaded['modules.sync_util'] = sync_util_server
local sync_grid_server_mod = dofile('modules/spatial/sync_grid.lua')
local SyncGridServer = sync_grid_server_mod()

-- Client variant
fxmock.setServer(false)
local sync_util_client = dofile('modules/spatial/sync_util.lua')
package.loaded['modules.sync_util'] = sync_util_client
local sync_grid_client_mod = dofile('modules/spatial/sync_grid.lua')
local SyncGridClient = sync_grid_client_mod()

-- ═══════════════════════════════════════════════════════════════════════════
-- SERVER TESTS
-- ═══════════════════════════════════════════════════════════════════════════

TestSyncGridServer = {}

function TestSyncGridServer:setUp()
    fxmock.reset()
end

function TestSyncGridServer:test_insert_returns_handle()
    local grid = SyncGridServer('sg_insert')
    local h = grid:insert(10, 20, 30, { type = 'plant' })
    lu.assertIsNumber(h)
    grid:destroy()
end

function TestSyncGridServer:test_insert_increments_count()
    local grid = SyncGridServer('sg_count')
    grid:insert(0, 0, 0, 'a')
    grid:insert(10, 10, 10, 'b')
    lu.assertEquals(grid:count(), 2)
    grid:destroy()
end

function TestSyncGridServer:test_query_finds_inserted()
    local grid = SyncGridServer('sg_query')
    grid:insert(100, 200, 50, { type = 'plant' })
    local hits = grid:query(100, 200, 50, 10)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1].data.type, 'plant')
    grid:destroy()
end

function TestSyncGridServer:test_nearest()
    local grid = SyncGridServer('sg_nearest')
    grid:insert(10, 0, 0, 'close')
    grid:insert(100, 0, 0, 'far')
    local data = grid:nearest(0, 0, 0, 50)
    lu.assertEquals(data, 'close')
    grid:destroy()
end

function TestSyncGridServer:test_update()
    local grid = SyncGridServer('sg_update')
    local h = grid:insert(0, 0, 0, 'mover')
    lu.assertTrue(grid:update(h, 500, 500, 500))
    lu.assertEquals(#grid:query(0, 0, 0, 10), 0)
    lu.assertEquals(#grid:query(500, 500, 500, 10), 1)
    grid:destroy()
end

function TestSyncGridServer:test_update_invalid()
    local grid = SyncGridServer('sg_upd_bad')
    lu.assertFalse(grid:update(999, 0, 0, 0))
    grid:destroy()
end

function TestSyncGridServer:test_remove()
    local grid = SyncGridServer('sg_remove')
    local h = grid:insert(10, 20, 30, 'data')
    lu.assertTrue(grid:remove(h))
    lu.assertEquals(grid:count(), 0)
    grid:destroy()
end

function TestSyncGridServer:test_remove_invalid()
    local grid = SyncGridServer('sg_rm_bad')
    lu.assertFalse(grid:remove(999))
    grid:destroy()
end

function TestSyncGridServer:test_clear()
    local grid = SyncGridServer('sg_clear')
    grid:insert(0, 0, 0, 'a')
    grid:insert(10, 10, 10, 'b')
    grid:clear()
    lu.assertEquals(grid:count(), 0)
    grid:destroy()
end

function TestSyncGridServer:test_clear_emits_event()
    fxmock.reset()
    local grid = SyncGridServer('sg_clear_emit')
    grid:insert(0, 0, 0, 'x')
    fxmock.emitted_client = {}
    grid:clear()
    local found = false
    for _, e in ipairs(fxmock.emitted_client) do
        if e.name:match(':clear$') then found = true end
    end
    lu.assertTrue(found)
    grid:destroy()
end

function TestSyncGridServer:test_snapshot_on_request()
    fxmock.reset()
    local grid = SyncGridServer('sg_snap')
    grid:insert(10, 20, 30, { strain = 'og' })
    grid:insert(40, 50, 60, { strain = 'kush' })

    fxmock.emitted_client = {}
    _G.source = 5
    fxmock.fire('ashes:sync:sg_snap:request_sync')

    lu.assertTrue(#fxmock.emitted_client > 0)
    local payload = fxmock.emitted_client[1].args[1]
    lu.assertNotNil(payload.seq)
    lu.assertNotNil(payload.points)
    lu.assertEquals(payload.chunk_idx, 1)
    lu.assertEquals(#payload.points, 2)

    -- Verify compact serialization format
    local pt = payload.points[1]
    lu.assertNotNil(pt.h)
    lu.assertNotNil(pt.x)
    lu.assertNotNil(pt.y)
    lu.assertNotNil(pt.z)
    lu.assertNotNil(pt.d)
    grid:destroy()
end

function TestSyncGridServer:test_empty_snapshot()
    fxmock.reset()
    local grid = SyncGridServer('sg_empty_snap')
    fxmock.emitted_client = {}
    _G.source = 1
    fxmock.fire('ashes:sync:sg_empty_snap:request_sync')
    lu.assertTrue(#fxmock.emitted_client > 0)
    lu.assertEquals(#fxmock.emitted_client[1].args[1].points, 0)
    grid:destroy()
end

function TestSyncGridServer:test_destroy_idempotent()
    local grid = SyncGridServer('sg_destr')
    grid:destroy()
    grid:destroy()
end

-- ═══════════════════════════════════════════════════════════════════════════
-- CLIENT TESTS
-- ═══════════════════════════════════════════════════════════════════════════

TestSyncGridClient = {}

function TestSyncGridClient:setUp()
    fxmock.reset()
end

local function make_grid_client(channel)
    local client = SyncGridClient(channel)
    local prefix = 'ashes:sync:' .. channel .. ':'
    return client, prefix
end

function TestSyncGridClient:test_empty_query()
    local client = make_grid_client('sgc_empty')
    lu.assertEquals(#client:query(0, 0, 0, 100), 0)
    lu.assertEquals(client:count(), 0)
    client:destroy()
end

function TestSyncGridClient:test_snapshot_application()
    local client, prefix = make_grid_client('sgc_snap')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 5,
        chunk_idx = 1,
        total_chunks = 1,
        points = {
            { h = 1, x = 10, y = 20, z = 30, d = { type = 'plant' } },
            { h = 2, x = 40, y = 50, z = 60, d = { type = 'marker' } },
        },
    })

    lu.assertEquals(client:count(), 2)
    local hits = client:query(10, 20, 30, 5)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1].data.type, 'plant')
    client:destroy()
end

function TestSyncGridClient:test_snapshot_multi_chunk()
    local client, prefix = make_grid_client('sgc_multi')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 10, chunk_idx = 1, total_chunks = 2,
        points = { { h = 1, x = 0, y = 0, z = 0, d = 'a' } },
    })
    lu.assertEquals(client:count(), 0)  -- waiting for chunk 2

    fxmock.fire(prefix .. 'snapshot', {
        seq = 10, chunk_idx = 2, total_chunks = 2,
        points = { { h = 2, x = 100, y = 100, z = 100, d = 'b' } },
    })
    lu.assertEquals(client:count(), 2)
    client:destroy()
end

function TestSyncGridClient:test_delta_insert()
    local client, prefix = make_grid_client('sgc_d_ins')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1, points = {},
    })

    fxmock.fire(prefix .. 'delta', {
        { action = 'insert', handle = 1, x = 10, y = 20, z = 30, data = 'new', seq = 1 },
    })

    lu.assertEquals(client:count(), 1)
    local hits = client:query(10, 20, 30, 5)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1].data, 'new')
    client:destroy()
end

function TestSyncGridClient:test_delta_update()
    local client, prefix = make_grid_client('sgc_d_upd')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1,
        points = { { h = 1, x = 0, y = 0, z = 0, d = 'mover' } },
    })

    fxmock.fire(prefix .. 'delta', {
        { action = 'update', handle = 1, x = 500, y = 500, z = 500, seq = 1 },
    })

    lu.assertEquals(#client:query(0, 0, 0, 10), 0)
    lu.assertEquals(#client:query(500, 500, 500, 10), 1)
    lu.assertEquals(client:count(), 1)
    client:destroy()
end

function TestSyncGridClient:test_delta_remove()
    local client, prefix = make_grid_client('sgc_d_rm')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1,
        points = { { h = 1, x = 10, y = 20, z = 30, d = 'gone' } },
    })

    fxmock.fire(prefix .. 'delta', {
        { action = 'remove', handle = 1, seq = 1 },
    })

    lu.assertEquals(client:count(), 0)
    client:destroy()
end

function TestSyncGridClient:test_stale_delta_filtered()
    local client, prefix = make_grid_client('sgc_stale')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 5, chunk_idx = 1, total_chunks = 1, points = {},
    })

    -- seq=3 and seq=5 should be ignored
    fxmock.fire(prefix .. 'delta', {
        { action = 'insert', handle = 1, x = 0, y = 0, z = 0, data = 'old', seq = 3 },
        { action = 'insert', handle = 2, x = 0, y = 0, z = 0, data = 'boundary', seq = 5 },
    })
    lu.assertEquals(client:count(), 0)

    -- seq=6 should apply
    fxmock.fire(prefix .. 'delta', {
        { action = 'insert', handle = 3, x = 0, y = 0, z = 0, data = 'fresh', seq = 6 },
    })
    lu.assertEquals(client:count(), 1)
    client:destroy()
end

function TestSyncGridClient:test_delta_insert_deduplicates()
    -- If a handle already exists (AoI re-enter), insert should replace
    local client, prefix = make_grid_client('sgc_dedup')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1,
        points = { { h = 1, x = 0, y = 0, z = 0, d = 'original' } },
    })

    fxmock.fire(prefix .. 'delta', {
        { action = 'insert', handle = 1, x = 100, y = 100, z = 100, data = 'replaced', seq = 1 },
    })

    lu.assertEquals(client:count(), 1)
    local hits = client:query(100, 100, 100, 10)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1].data, 'replaced')
    client:destroy()
end

function TestSyncGridClient:test_clear_event()
    local client, prefix = make_grid_client('sgc_clear')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 5, chunk_idx = 1, total_chunks = 1,
        points = { { h = 1, x = 0, y = 0, z = 0, d = 'x' } },
    })
    lu.assertEquals(client:count(), 1)

    fxmock.fire(prefix .. 'clear')
    lu.assertEquals(client:count(), 0)
    client:destroy()
end

function TestSyncGridClient:test_snapshot_replaces_old_data()
    local client, prefix = make_grid_client('sgc_replace')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 1, chunk_idx = 1, total_chunks = 1,
        points = { { h = 1, x = 0, y = 0, z = 0, d = 'old' } },
    })
    lu.assertEquals(client:count(), 1)

    fxmock.fire(prefix .. 'snapshot', {
        seq = 10, chunk_idx = 1, total_chunks = 1,
        points = { { h = 5, x = 100, y = 100, z = 100, d = 'new' } },
    })
    lu.assertEquals(client:count(), 1)
    lu.assertEquals(#client:query(0, 0, 0, 10), 0)
    lu.assertEquals(#client:query(100, 100, 100, 10), 1)
    client:destroy()
end

function TestSyncGridClient:test_nearest()
    local client, prefix = make_grid_client('sgc_nearest')

    fxmock.fire(prefix .. 'snapshot', {
        seq = 0, chunk_idx = 1, total_chunks = 1,
        points = {
            { h = 1, x = 10, y = 0, z = 0, d = 'close' },
            { h = 2, x = 100, y = 0, z = 0, d = 'far' },
        },
    })

    local data = client:nearest(0, 0, 0, 50)
    lu.assertEquals(data, 'close')
    client:destroy()
end

function TestSyncGridClient:test_destroy_idempotent()
    local client = make_grid_client('sgc_destr')
    client:destroy()
    client:destroy()
end

-- ═══════════════════════════════════════════════════════════════════════════
-- INTEGRATION: Server → Client
-- ═══════════════════════════════════════════════════════════════════════════

TestSyncGridIntegration = {}

function TestSyncGridIntegration:test_server_snapshot_feeds_client()
    fxmock.reset()

    local server = SyncGridServer('sg_integ')
    server:insert(10, 20, 30, { strain = 'og' })
    server:insert(40, 50, 60, { strain = 'kush' })

    fxmock.emitted_client = {}
    _G.source = 3
    fxmock.fire('ashes:sync:sg_integ:request_sync')

    -- Replay captured snapshot to a client
    local client, prefix = make_grid_client('sg_integ')
    for _, e in ipairs(fxmock.emitted_client) do
        if e.name:match(':snapshot$') then
            fxmock.fire(prefix .. 'snapshot', table.unpack(e.args))
        end
    end

    lu.assertEquals(client:count(), 2)
    local hits = client:query(10, 20, 30, 5)
    lu.assertEquals(#hits, 1)
    lu.assertEquals(hits[1].data.strain, 'og')

    server:destroy()
    client:destroy()
end
