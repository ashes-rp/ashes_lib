--[[
    require.lua — Custom module loader for FiveM's Lua 5.4 sandbox.

    Provides a `require` function supporting:
      - Local module loading (dot-separated paths → file paths)
      - Cross-resource loading via `@resourceName/path` syntax
      - Module caching with circular dependency detection
      - Read-only `package.loaded` proxy
      - Stack-based caller resource detection

    Usage (after bootstrap via init.lua):
      local SpatialMap = require 'modules.spatial_map'
      local Other      = require '@other_resource/modules/something'
]]

local loaded  = {}   -- real cache: modName → module value
local loading = {}   -- set of module names currently being loaded (circular guard)

--- Detect the resource name of the calling code by walking the call stack.
-- FiveM sets debug source fields to `@@resourceName/path/file.lua`.
-- @param offset  Extra stack levels to skip (default 0)
-- @return resource name string
local function callerResource(offset)
    offset = offset or 0
    -- Start at level 3: 0=getinfo, 1=callerResource, 2=require, 3=caller
    for level = 3 + offset, 16 do
        local info = debug.getinfo(level, 'S')
        if not info then break end
        local src = info.source
        -- FiveM format: @@resourceName/path/to/file.lua
        if src then
            local resource = src:match('^@@([^/]+)/')
            if resource then
                return resource
            end
        end
    end
    -- Fallback: use the resource this code is running in
    return GetCurrentResourceName()
end

--- Search for a module file using path templates.
-- @param resource  Resource name to load from
-- @param modPath   Module path with `/` separators (dots already converted)
-- @return filePath, fileContent on success; nil, errorMsg on failure
local function searchpath(resource, modPath)
    local templates = { '%s.lua', '%s/init.lua' }
    local tried = {}

    for _, tmpl in ipairs(templates) do
        local path = tmpl:format(modPath)
        local content = LoadResourceFile(resource, path)
        if content then
            return path, content
        end
        tried[#tried + 1] = ("\n\tno file '%s' in resource '%s'"):format(path, resource)
    end

    return nil, table.concat(tried)
end

--- Compile and execute a module's source code.
-- @param resource  Resource the file belongs to
-- @param path      File path within the resource
-- @param source    Lua source code
-- @return The value returned by the module chunk
local function loadModule(resource, path, source)
    -- Chunk name uses @@resource/path for proper FiveM stack traces
    local chunkName = ('@@%s/%s'):format(resource, path)
    local fn, err = load(source, chunkName, 't', _ENV)
    if not fn then
        error(("Failed to compile '%s': %s"):format(chunkName, err), 3)
    end
    return fn()
end

--- Parse a module name into resource and file path components.
-- @param modName   Module name (e.g. 'modules.spatial_map' or '@ashes/modules/spatial_map')
-- @return resource, modPath (with `/` separators, no extension)
local function resolve(modName)
    -- Cross-resource: @resourceName/path/to/module
    if modName:sub(1, 1) == '@' then
        local resource, path = modName:match('^@([^/]+)/(.+)$')
        if not resource then
            error(("Invalid cross-resource module name: '%s'"):format(modName), 3)
        end
        -- Strip .lua extension if someone passed it explicitly
        path = path:gsub('%.lua$', '')
        return resource, path
    end

    -- Local module: dots become directory separators
    local modPath = modName:gsub('%.', '/')
    local resource = callerResource(1)
    return resource, modPath
end

--- Require a module by name.
-- @param modName  Module name — dot-separated local path or @resource/path
-- @return The cached module value
local function require(modName)
    assert(type(modName) == 'string', ("module name must be a string, got %s"):format(type(modName)))

    -- 1. Return from cache
    if loaded[modName] ~= nil then
        local val = loaded[modName]
        -- Modules that returned nil were stored as `true`
        if val == true then return nil end
        return val
    end

    -- 2. Circular dependency check
    if loading[modName] then
        error(("Circular dependency detected: '%s' is already being loaded"):format(modName), 2)
    end

    -- 3. Try native require first (for built-in Lua modules like string, table, etc.)
    local nativeRequire = _G.__native_require
    if nativeRequire then
        local ok, result = pcall(nativeRequire, modName)
        if ok then
            loaded[modName] = result == nil and true or result
            return result
        end
    end

    -- 4. Try package.preload
    if package and package.preload and package.preload[modName] then
        loading[modName] = true
        local ok, result = pcall(package.preload[modName], modName)
        loading[modName] = nil
        if not ok then error(result, 2) end
        loaded[modName] = result == nil and true or result
        return result
    end

    -- 5. File-based loading
    local resource, modPath = resolve(modName)
    local path, content = searchpath(resource, modPath)

    if not path then
        error(("module '%s' not found:%s"):format(modName, content), 2)
    end

    loading[modName] = true
    local ok, result = pcall(loadModule, resource, path, content)
    loading[modName] = nil

    if not ok then error(result, 2) end

    -- Cache the result (store `true` for nil returns to distinguish from "not loaded")
    loaded[modName] = result == nil and true or result
    return result
end

--- Create a read-only proxy for package.loaded that reads from our cache.
local loadedProxy = setmetatable({}, {
    __index = function(_, key)
        local val = loaded[key]
        if val == true then return nil end
        return val
    end,
    __newindex = function()
        error("package.loaded is read-only — modules are cached internally by require", 2)
    end,
    __pairs = function()
        return function(_, key)
            local k, v = next(loaded, key)
            if v == true then v = nil end
            return k, v
        end, nil, nil
    end,
    __len = function()
        local n = 0
        for _ in pairs(loaded) do n = n + 1 end
        return n
    end,
})

return {
    require = require,
    loadedProxy = loadedProxy,
}
