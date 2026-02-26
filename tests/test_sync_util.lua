local lu = require('luaunit')

-- Load module (fxmock is pre-loaded by the test runner)
local sync_util = dofile('modules/spatial/sync_util.lua')

-- ── chunk() Tests ───────────────────────────────────────────────────────────

TestChunk = {}

function TestChunk:test_empty_array()
    local result = sync_util.chunk({})
    lu.assertEquals(#result, 0)
end

function TestChunk:test_single_element()
    local result = sync_util.chunk({42}, 5)
    lu.assertEquals(#result, 1)
    lu.assertEquals(result[1], {42})
end

function TestChunk:test_exact_fit()
    local arr = {1, 2, 3}
    local result = sync_util.chunk(arr, 3)
    lu.assertEquals(#result, 1)
    lu.assertEquals(result[1], {1, 2, 3})
end

function TestChunk:test_splits_evenly()
    local arr = {1, 2, 3, 4, 5, 6}
    local result = sync_util.chunk(arr, 3)
    lu.assertEquals(#result, 2)
    lu.assertEquals(result[1], {1, 2, 3})
    lu.assertEquals(result[2], {4, 5, 6})
end

function TestChunk:test_remainder_chunk()
    local arr = {1, 2, 3, 4, 5}
    local result = sync_util.chunk(arr, 3)
    lu.assertEquals(#result, 2)
    lu.assertEquals(result[1], {1, 2, 3})
    lu.assertEquals(result[2], {4, 5})
end

function TestChunk:test_default_size_200()
    -- Build an array of 201 elements
    local arr = {}
    for i = 1, 201 do arr[i] = i end
    local result = sync_util.chunk(arr)
    lu.assertEquals(#result, 2)
    lu.assertEquals(#result[1], 200)
    lu.assertEquals(#result[2], 1)
end

function TestChunk:test_size_one()
    local arr = {10, 20, 30}
    local result = sync_util.chunk(arr, 1)
    lu.assertEquals(#result, 3)
    lu.assertEquals(result[1], {10})
    lu.assertEquals(result[2], {20})
    lu.assertEquals(result[3], {30})
end

-- ── SyncTransport Tests ─────────────────────────────────────────────────────

TestSyncTransport = {}

function TestSyncTransport:setUp()
    fxmock.reset()
end

function TestSyncTransport:test_event_name()
    local t = sync_util.SyncTransport('my_channel')
    lu.assertEquals(t:event('test'), 'ashes:sync:my_channel:test')
end

function TestSyncTransport:test_prefix()
    local t = sync_util.SyncTransport('ch1')
    lu.assertEquals(t.prefix, 'ashes:sync:ch1:')
end

function TestSyncTransport:test_on_registers_event()
    local t = sync_util.SyncTransport('ch1')
    t:on('test_event', function() end)
    lu.assertTrue(fxmock.registered_events['ashes:sync:ch1:test_event'])
end

function TestSyncTransport:test_on_stores_handler()
    local t = sync_util.SyncTransport('ch1')
    t:on('ev1', function() end)
    lu.assertEquals(#t.handlers, 1)
    lu.assertEquals(t.handlers[1].name, 'ashes:sync:ch1:ev1')
end

function TestSyncTransport:test_destroy_removes_handlers()
    local t = sync_util.SyncTransport('ch1')
    t:on('ev1', function() end)
    t:on('ev2', function() end)
    local ref1 = t.handlers[1].ref
    local ref2 = t.handlers[2].ref
    t:destroy()
    lu.assertNil(fxmock.getHandler(ref1))
    lu.assertNil(fxmock.getHandler(ref2))
    lu.assertEquals(#t.handlers, 0)
end

function TestSyncTransport:test_multiple_channels_independent()
    local t1 = sync_util.SyncTransport('alpha')
    local t2 = sync_util.SyncTransport('beta')
    lu.assertNotEquals(t1:event('sync'), t2:event('sync'))
end

-- ── BatchAccumulator Tests ──────────────────────────────────────────────────
-- Note: IS_SERVER is false (mocked), so the flush loop doesn't start.
-- We test the queue and sequence mechanics directly.

TestBatchAccumulator = {}

function TestBatchAccumulator:test_initial_seq_zero()
    local ba = sync_util.BatchAccumulator(100, function() end)
    lu.assertEquals(ba:currentSeq(), 0)
end

function TestBatchAccumulator:test_push_increments_seq()
    local ba = sync_util.BatchAccumulator(100, function() end)
    ba:push({ action = 'insert' })
    lu.assertEquals(ba:currentSeq(), 1)
    ba:push({ action = 'update' })
    lu.assertEquals(ba:currentSeq(), 2)
end

function TestBatchAccumulator:test_push_assigns_seq_to_op()
    local ba = sync_util.BatchAccumulator(100, function() end)
    local op = { action = 'insert' }
    ba:push(op)
    lu.assertEquals(op.seq, 1)
end

function TestBatchAccumulator:test_push_adds_to_queue()
    local ba = sync_util.BatchAccumulator(100, function() end)
    ba:push({ action = 'insert' })
    ba:push({ action = 'remove' })
    lu.assertEquals(#ba.queue, 2)
end

function TestBatchAccumulator:test_destroy_clears_queue()
    local ba = sync_util.BatchAccumulator(100, function() end)
    ba:push({ action = 'insert' })
    ba:destroy()
    lu.assertEquals(#ba.queue, 0)
    lu.assertFalse(ba.running)
end

-- ── AoITracker Tests ────────────────────────────────────────────────────────
-- IS_SERVER is false so the position tick thread doesn't start.
-- We test the pure computation methods directly.

TestAoITracker = {}

function TestAoITracker:test_compute_visible_empty()
    local aoi = sync_util.AoITracker(100, 500, nil, nil, function() return {} end)
    local vis = aoi:_computeVisible(0, 0, 0)
    local count = 0
    for _ in pairs(vis) do count = count + 1 end
    lu.assertEquals(count, 0)
end

function TestAoITracker:test_compute_visible_in_range()
    local points = {
        [1] = { x = 5, y = 0, z = 0 },
        [2] = { x = 200, y = 0, z = 0 },
    }
    local aoi = sync_util.AoITracker(100, 500, nil, nil, function() return points end)
    local vis = aoi:_computeVisible(0, 0, 0)
    lu.assertTrue(vis[1])
    lu.assertNil(vis[2])
end

function TestAoITracker:test_diff_enter_callback()
    local entered = nil
    local aoi = sync_util.AoITracker(100, 500,
        function(src, handles) entered = { src = src, handles = handles } end,
        nil,
        function() return {} end
    )
    aoi:_diff(42, {}, { [1] = true, [2] = true })
    lu.assertNotNil(entered)
    lu.assertEquals(entered.src, 42)
    lu.assertEquals(#entered.handles, 2)
end

function TestAoITracker:test_diff_leave_callback()
    local left = nil
    local aoi = sync_util.AoITracker(100, 500,
        nil,
        function(src, handles) left = { src = src, handles = handles } end,
        function() return {} end
    )
    aoi:_diff(42, { [1] = true, [3] = true }, {})
    lu.assertNotNil(left)
    lu.assertEquals(left.src, 42)
    lu.assertEquals(#left.handles, 2)
end

function TestAoITracker:test_diff_no_change()
    local enter_called = false
    local leave_called = false
    local aoi = sync_util.AoITracker(100, 500,
        function() enter_called = true end,
        function() leave_called = true end,
        function() return {} end
    )
    local vis = { [1] = true, [2] = true }
    aoi:_diff(1, vis, vis)
    lu.assertFalse(enter_called)
    lu.assertFalse(leave_called)
end

function TestAoITracker:test_check_mutation_insert_in_range()
    local entered = nil
    local aoi = sync_util.AoITracker(100, 500,
        function(src, handles) entered = { src = src, handles = handles } end,
        nil,
        function() return {} end
    )
    -- Simulate a tracked player at origin
    aoi.positions[1] = { x = 0, y = 0, z = 0 }
    aoi.visible[1] = {}

    aoi:checkMutation({ action = 'insert', handle = 42, x = 10, y = 0, z = 0 })
    lu.assertNotNil(entered)
    lu.assertEquals(entered.handles[1], 42)
end

function TestAoITracker:test_check_mutation_remove()
    local left = nil
    local aoi = sync_util.AoITracker(100, 500,
        nil,
        function(src, handles) left = { src = src, handles = handles } end,
        function() return {} end
    )
    aoi.positions[1] = { x = 0, y = 0, z = 0 }
    aoi.visible[1] = { [42] = true }

    aoi:checkMutation({ action = 'remove', handle = 42 })
    lu.assertNotNil(left)
    lu.assertEquals(left.handles[1], 42)
    lu.assertNil(aoi.visible[1][42])
end

function TestAoITracker:test_check_mutation_update_leaves_range()
    local left = nil
    local aoi = sync_util.AoITracker(10, 500,
        nil,
        function(src, handles) left = { src = src, handles = handles } end,
        function() return {} end
    )
    aoi.positions[1] = { x = 0, y = 0, z = 0 }
    aoi.visible[1] = { [42] = true }

    aoi:checkMutation({ action = 'update', handle = 42, x = 500, y = 0, z = 0 })
    lu.assertNotNil(left)
    lu.assertEquals(left.handles[1], 42)
end

function TestAoITracker:test_remove_player()
    local aoi = sync_util.AoITracker(100, 500, nil, nil, function() return {} end)
    aoi.positions[1] = { x = 0, y = 0, z = 0 }
    aoi.visible[1] = { [1] = true }
    aoi:removePlayer(1)
    lu.assertNil(aoi.positions[1])
    lu.assertNil(aoi.visible[1])
end

function TestAoITracker:test_get_visible_default()
    local aoi = sync_util.AoITracker(100, 500, nil, nil, function() return {} end)
    local vis = aoi:getVisible(999)
    lu.assertNotNil(vis)
    local count = 0
    for _ in pairs(vis) do count = count + 1 end
    lu.assertEquals(count, 0)
end

function TestAoITracker:test_get_position()
    local aoi = sync_util.AoITracker(100, 500, nil, nil, function() return {} end)
    aoi.positions[1] = { x = 10, y = 20, z = 30 }
    local pos = aoi:getPosition(1)
    lu.assertEquals(pos.x, 10)
    lu.assertEquals(pos.y, 20)
    lu.assertEquals(pos.z, 30)
end

function TestAoITracker:test_destroy()
    local aoi = sync_util.AoITracker(100, 500, nil, nil, function() return {} end)
    aoi.positions[1] = { x = 0, y = 0, z = 0 }
    aoi:destroy()
    lu.assertFalse(aoi.running)
    local count = 0
    for _ in pairs(aoi.positions) do count = count + 1 end
    lu.assertEquals(count, 0)
end

-- ── Module Exports ──────────────────────────────────────────────────────────

TestSyncUtilExports = {}

function TestSyncUtilExports:test_all_exports_present()
    lu.assertNotNil(sync_util.SyncTransport)
    lu.assertNotNil(sync_util.BatchAccumulator)
    lu.assertNotNil(sync_util.AoITracker)
    lu.assertNotNil(sync_util.chunk)
    lu.assertNotNil(sync_util.IS_SERVER)
end

function TestSyncUtilExports:test_is_server_false_in_test()
    lu.assertFalse(sync_util.IS_SERVER)
end
