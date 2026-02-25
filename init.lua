--[[
    init.lua — Bootstrap for the ashes library resource.

    Validates Lua 5.4, loads the custom require system, and exposes
    `lib` globally for consumer resources.

    Consumer resources add to their fxmanifest:
      shared_script '@ashes/init.lua'

    Then use:
      local SpatialMap = require 'modules.spatial_map'
]]

-- Validate Lua 5.4 is enabled
assert(rawget(_G, 'table').unpack, "ashes requires lua54 'yes' in fxmanifest.lua")

local resourceName = GetCurrentResourceName()

-- Bootstrap: load modules/require.lua directly since require doesn't exist yet
local source = LoadResourceFile(resourceName, 'modules/require.lua')
assert(source, "Failed to load modules/require.lua — is ashes resource started?")

local fn, err = load(source, ('@@%s/modules/require.lua'):format(resourceName), 't', _ENV)
assert(fn, ("Failed to compile modules/require.lua: %s"):format(err or ''))

local reqModule = fn()

-- Preserve the native require before overriding
_G.__native_require = _G.require

-- Override global require
_ENV.require = reqModule.require

-- Expose package.loaded as read-only proxy
if not package then _G.package = {} end
package.loaded = reqModule.loadedProxy

-- Expose lib object globally
local lib = lib or {}
lib.name = resourceName
lib.require = reqModule.require

_ENV.lib = lib
