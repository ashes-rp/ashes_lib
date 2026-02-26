local lu = require('luaunit')

-- ── Test-specific LoadResourceFile override ─────────────────────────────────
-- We override LoadResourceFile to read from a mock_files table instead of
-- disk, giving precise control over what the custom require sees.

local mock_files = {}

local function install_require_mocks()
    fxmock.setResourceName('test_resource')
    fxmock.setLoadResourceFile(function(resource, path)
        local key = resource .. '/' .. path
        return mock_files[key]
    end)
end

install_require_mocks()

-- ── Load the require module ─────────────────────────────────────────────────
-- We load it fresh via dofile; it returns { require, loadedProxy }.

local req_mod = dofile('modules/require.lua')
local custom_require = req_mod.require
local loaded_proxy = req_mod.loadedProxy

-- ── Resolution & Loading Tests ──────────────────────────────────────────────

TestRequireLoading = {}

function TestRequireLoading:setUp()
    mock_files = {}
    install_require_mocks()
end

function TestRequireLoading:test_load_simple_module()
    mock_files['test_resource/mymod.lua'] = 'return { value = 42 }'
    -- Note: callerResource falls back to GetCurrentResourceName since
    -- debug.getinfo source won't have @@resource format in test env
    local mod = custom_require('mymod')
    lu.assertNotNil(mod)
    lu.assertEquals(mod.value, 42)
end

function TestRequireLoading:test_dot_separated_path()
    mock_files['test_resource/modules/utils.lua'] = 'return "utils_loaded"'
    local result = custom_require('modules.utils')
    lu.assertEquals(result, 'utils_loaded')
end

function TestRequireLoading:test_init_lua_fallback()
    -- When module.lua doesn't exist, tries module/init.lua
    mock_files['test_resource/mypackage/init.lua'] = 'return "from_init"'
    local result = custom_require('mypackage')
    lu.assertEquals(result, 'from_init')
end

function TestRequireLoading:test_cross_resource_loading()
    mock_files['other_resource/lib/helper.lua'] = 'return { help = true }'
    local mod = custom_require('@other_resource/lib/helper')
    lu.assertNotNil(mod)
    lu.assertTrue(mod.help)
end

function TestRequireLoading:test_cross_resource_strips_lua_extension()
    mock_files['other_resource/lib/helper.lua'] = 'return "stripped"'
    local result = custom_require('@other_resource/lib/helper.lua')
    lu.assertEquals(result, 'stripped')
end

function TestRequireLoading:test_module_not_found_error()
    lu.assertErrorMsgContains("not found", function()
        custom_require('nonexistent_module_xyz')
    end)
end

function TestRequireLoading:test_invalid_cross_resource_syntax()
    lu.assertErrorMsgContains("Invalid cross-resource", function()
        custom_require('@')
    end)
end

function TestRequireLoading:test_non_string_arg_error()
    lu.assertErrorMsgContains("string", function()
        custom_require(123)
    end)
end

-- ── Caching Tests ───────────────────────────────────────────────────────────

TestRequireCaching = {}

function TestRequireCaching:setUp()
    mock_files = {}
    install_require_mocks()
end

function TestRequireCaching:test_returns_cached_value()
    local call_count = 0
    mock_files['test_resource/cached_mod.lua'] = [[
        _G._test_cached_count = (_G._test_cached_count or 0) + 1
        return { count = _G._test_cached_count }
    ]]
    local first = custom_require('cached_mod')
    local second = custom_require('cached_mod')
    lu.assertEquals(first, second)  -- Same table reference
end

function TestRequireCaching:test_nil_return_cached()
    mock_files['test_resource/nil_mod.lua'] = '-- returns nil'
    local result = custom_require('nil_mod')
    lu.assertNil(result)
    -- Second call should also return nil (not re-execute)
    local result2 = custom_require('nil_mod')
    lu.assertNil(result2)
end

-- ── Circular Dependency Tests ───────────────────────────────────────────────

TestRequireCircular = {}

function TestRequireCircular:setUp()
    mock_files = {}
    install_require_mocks()
end

function TestRequireCircular:test_circular_dependency_detected()
    -- Module that tries to require itself. In FiveM, init.lua overrides
    -- the global require, so we simulate that here temporarily.
    local orig_require = _G.require
    _G.require = custom_require

    mock_files['test_resource/circular_self.lua'] = [[
        return require('circular_self')
    ]]
    lu.assertErrorMsgContains("Circular dependency", function()
        custom_require('circular_self')
    end)

    _G.require = orig_require
end

-- ── package.loaded Proxy Tests ──────────────────────────────────────────────

TestLoadedProxy = {}

function TestLoadedProxy:test_read_only()
    lu.assertErrorMsgContains("read-only", function()
        loaded_proxy['test'] = 'value'
    end)
end

function TestLoadedProxy:test_pairs_iterates()
    -- Should be iterable without error
    for k, v in pairs(loaded_proxy) do
        -- Just verifying it doesn't error
        lu.assertNotNil(k)
    end
end

function TestLoadedProxy:test_len()
    -- Should return a number without error
    local n = #loaded_proxy
    lu.assertIsNumber(n)
end

-- ── Compile Error Tests ─────────────────────────────────────────────────────

TestRequireCompileError = {}

function TestRequireCompileError:setUp()
    mock_files = {}
    install_require_mocks()
end

function TestRequireCompileError:test_syntax_error()
    mock_files['test_resource/bad_syntax.lua'] = 'this is not valid lua @@@@'
    lu.assertError(function()
        custom_require('bad_syntax')
    end)
end

-- ── package.preload Tests ───────────────────────────────────────────────────

TestRequirePreload = {}

function TestRequirePreload:test_preload_used()
    if not package then _G.package = {} end
    if not package.preload then package.preload = {} end
    package.preload['preloaded_test_mod'] = function()
        return { preloaded = true }
    end
    local mod = custom_require('preloaded_test_mod')
    lu.assertNotNil(mod)
    lu.assertTrue(mod.preloaded)
    -- Clean up
    package.preload['preloaded_test_mod'] = nil
end
