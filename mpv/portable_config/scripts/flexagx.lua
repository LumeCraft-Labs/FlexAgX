-- FlexAgX v2.0

local msg = require "mp.msg"
local options = {
    load = true,
    profile = "lite",
    hdr_policy = "bypass",
    full_shader = "~~/shaders/FlexAgX_RT.glsl",
    lite_shader = "~~/shaders/FlexAgX_lite_RT.glsl",
    reset_on_seek = true,
    sync_playback_speed = true,
    auto_transfer_encoding = true,
    dither_mode = "mpv",
    dither_depth = 8,
}

require "mp.options".read_options(options, "flexagx")

if options.load == false then
    msg.info("脚本已被初始化禁用")
    return
end

local min_major = 0
local min_minor = 40
local min_patch = 0
local mpv_ver_curr = mp.get_property_native("mpv-version", "unknown")
local function incompat_check(full_str, tar_major, tar_minor, tar_patch)
    if type(full_str) ~= "string" or full_str == "unknown" then
        return true
    end
    local clean_ver_str = full_str:gsub("^[^%d]*", "")
    local major, minor, patch = clean_ver_str:match("^(%d+)%.(%d+)%.(%d+)")
    if not major or not minor then
        return true
    end
    major = tonumber(major)
    minor = tonumber(minor)
    patch = tonumber(patch or 0)
    if major < tar_major then
        return true
    elseif major == tar_major then
        if minor < tar_minor then
            return true
        elseif minor == tar_minor and patch < tar_patch then
            return true
        end
    end
    return false
end
if incompat_check(mpv_ver_curr, min_major, min_minor, min_patch) then
    msg.warn("当前 mpv 版本 (" .. tostring(mpv_ver_curr)
        .. ") 低于 " .. min_major .. "." .. min_minor .. "." .. min_patch
        .. "，已终止脚本。")
    return
end

local schedule_reconcile

local platform = mp.get_property("platform", "")
local reset_epoch = 0
local reconcile_pending = false
local known_managed_paths = {}
local warned_missing = {}

local function lower(value)
    return type(value) == "string" and string.lower(value) or ""
end

local function expand_path(path)
    if type(path) ~= "string" or path == "" then
        return nil
    end
    local expanded = mp.command_native({"expand-path", path})
    if type(expanded) ~= "string" or expanded == "" then
        return nil
    end
    return expanded:gsub("\\", "/")
end

local function normalized_path(path)
    local expanded = expand_path(path)
    if not expanded then
        return nil
    end
    if platform == "windows" then
        expanded = expanded:lower()
    end
    return expanded
end

local function shader_name(path)
    local name = path and path:match("([^/\\]+)$") or "shader"
    name = name:gsub("%.[^%.]+$", "")
    return name
end

local function array_paths(value)
    local result = {}
    if type(value) == "table" then
        for _, item in ipairs(value) do
            if type(item) == "string" and item ~= "" then
                result[#result + 1] = item
            end
        end
    elseif type(value) == "string" and value ~= "" then
        result[1] = value
    end
    return result
end

local function option_map(value)
    local result = {}
    if type(value) ~= "table" then
        if type(value) == "string" and value ~= "" then
            for item in value:gmatch("[^,]+") do
                local key, val = item:match("^%s*([^=]+)%s*=(.*)$")
                if key and val then
                    result[key:match("^%s*(.-)%s*$")] =
                        val:match("^%s*(.-)%s*$")
                end
            end
        end
        return result
    end

    local numeric = true
    for key in pairs(value) do
        if type(key) ~= "number" then
            numeric = false
            break
        end
    end
    if not numeric then
        for key, item in pairs(value) do
            result[tostring(key)] = tostring(item)
        end
        return result
    end

    for index = 1, #value, 2 do
        if value[index] ~= nil and value[index + 1] ~= nil then
            result[tostring(value[index])] = tostring(value[index + 1])
        end
    end
    return result
end

local function map_signature(value)
    local keys = {}
    for key in pairs(value or {}) do
        keys[#keys + 1] = key
    end
    table.sort(keys)
    local result = {}
    for _, key in ipairs(keys) do
        result[#result + 1] = key .. "=" .. tostring(value[key])
    end
    return table.concat(result, "\n")
end

local function path_signature(paths)
    local result = {}
    for _, path in ipairs(paths) do
        result[#result + 1] = normalized_path(path) or tostring(path)
    end
    return table.concat(result, "\n")
end

local function same_paths(left, right)
    return path_signature(left) == path_signature(right)
end

local function remember_managed_path(path)
    local normalized = normalized_path(path)
    if normalized then
        known_managed_paths[normalized] = true
    end
end

local function is_managed_path(path)
    local normalized = normalized_path(path)
    return normalized and known_managed_paths[normalized] == true or false
end

local function without_managed_paths(paths)
    local result = {}
    for _, path in ipairs(paths) do
        if not is_managed_path(path) then
            result[#result + 1] = path
        end
    end
    return result
end

local function is_hdr_gamma(params)
    if type(params) ~= "table" then
        return false
    end
    local gamma = lower(params.gamma)
    if gamma == "pq" or gamma == "hlg"
            or gamma == "st2084"
            or gamma == "bt.2100-pq"
            or gamma == "bt.2100-hlg" then
        return true
    end
    local light = lower(params.light)
    if light == "dolbyvision" or light == "hdr10"
            or light == "hdr10plus" or light == "hlg" then
        return true
    end
    return false
end

local function pipeline_is_hdr()
    local source = mp.get_property_native("video-params")
    local output = mp.get_property_native("video-out-params")
    local target = mp.get_property_native("video-target-params")

    local source_ready = false
    if type(source) == "table"
            and (source.gamma ~= nil or source.light ~= nil) then
        source_ready = true
    end

    for _, params in ipairs({source, output, target}) do
        if type(params) == "table"
                and (params.gamma ~= nil or params.light ~= nil) then
            if is_hdr_gamma(params) then
                return true, true
            end
        end
    end
    return false, source_ready
end

local function select_profile()
    local requested = lower(options.profile)
    if requested == "off" then
        return nil, "disabled"
    end
    if requested ~= "full" and requested ~= "lite" then
        msg.warn("invalid profile '" .. tostring(options.profile)
            .. "', using off")
        return nil, "invalid profile"
    end

    local hdr, has_transfer = pipeline_is_hdr()
    if not has_transfer then
        return nil, "video transfer unavailable"
    end
    if hdr then
        local policy = lower(options.hdr_policy)
        if policy == "bypass" or policy == "off" then
            return nil, "HDR bypass"
        elseif policy == "full" or policy == "lite" then
            requested = policy
        else
            msg.warn("invalid hdr_policy '" .. tostring(options.hdr_policy)
                .. "', bypassing HDR")
            return nil, "invalid HDR policy"
        end
    end
    return requested, nil
end

local function selected_shader(profile)
    local configured = profile == "lite"
        and options.lite_shader
        or options.full_shader
    local expanded = expand_path(configured)
    if not expanded then
        msg.error("cannot expand " .. profile .. " shader path: "
            .. tostring(configured))
        return nil
    end

    remember_managed_path(configured)
    if not (mp.utils and mp.utils.file_info) then
        return expanded
    end
    local info = mp.utils.file_info(expanded)
    if not info or not info.is_file then
        if not warned_missing[expanded] then
            msg.error("FlexAgX " .. profile .. " shader is missing: "
                .. expanded)
            warned_missing[expanded] = true
        end
        return nil
    end
    warned_missing[expanded] = nil
    return expanded
end

local function target_gamma_index()
    local params = mp.get_property_native("video-target-params")
    if type(params) ~= "table" then
        params = mp.get_property_native("video-out-params")
    end
    local gamma = type(params) == "table" and lower(params.gamma) or ""
    if gamma == "gamma2.2" or gamma == "gamma22"
            or gamma == "bt.1886" or gamma == "bt1886" then
        return 1
    end
    return 0
end

local function dither_values()
    local mode = lower(options.dither_mode)
    if mode == "mpv" then
        return 0, nil
    end
    if mode ~= "flexagx" then
        msg.warn("invalid dither_mode '" .. tostring(options.dither_mode)
            .. "', using mpv")
        return 0, nil
    end

    local depth = tonumber(options.dither_depth) or 8
    if depth == 10 then
        return 1, 1
    elseif depth == 16 then
        return 1, 2
    end
    if depth ~= 8 then
        msg.warn("invalid dither_depth '" .. tostring(options.dither_depth)
            .. "', using 8")
    end
    return 1, 0
end

local function set_managed_options(values, shader_path, profile)
    local prefix = shader_name(shader_path)
    local dithering, depth = dither_values()
    values[prefix .. "/Dithering"] = tostring(dithering)
    if depth ~= nil then
        values[prefix .. "/DitherDepth"] = tostring(depth)
    end

    if options.auto_transfer_encoding then
        local gamma = tostring(target_gamma_index())
        values[prefix .. "/InputEncoding"] = gamma
        values[prefix .. "/OutputEncoding"] = gamma
    end

    if profile == "full" then
        values[prefix .. "/ResetEpoch"] = tostring(reset_epoch)
        local speed = options.sync_playback_speed
            and (mp.get_property_number("speed", 1.0) or 1.0)
            or 1.0
        values[prefix .. "/PlaybackSpeed"] =
            string.format("%.9g", speed)
    end
end

local function next_reset_epoch()
    reset_epoch = reset_epoch + 1
    if reset_epoch > 2147483647 then
        reset_epoch = 1
    end
end

local function apply_route(profile, shader_path)
    local current_shaders = array_paths(
        mp.get_property_native("glsl-shaders"))
    local external = without_managed_paths(current_shaders)
    local desired = {}
    for _, path in ipairs(external) do
        desired[#desired + 1] = path
    end
    if shader_path then
        desired[#desired + 1] = shader_path
    end

    local option_values = option_map(
        mp.get_property_native("glsl-shader-opts"))
    if shader_path then
        set_managed_options(
            option_values, shader_path, profile)
    end

    local desired_options = map_signature(option_values)
    local current_options = map_signature(option_map(
        mp.get_property_native("glsl-shader-opts")))
    if desired_options ~= current_options then
        local ok, err = pcall(
            mp.set_property_native, "glsl-shader-opts", option_values)
        if not ok or err == false then
            msg.error("failed to update shader options: "
                .. tostring(err))
            return false
        end
    end

    if not same_paths(current_shaders, desired) then
        local ok, err = pcall(
            mp.set_property_native, "glsl-shaders", desired)
        if not ok or err == false then
            msg.error("failed to update shader chain: "
                .. tostring(err))
            return false
        end
    end

    return true
end

local function reconcile()
    remember_managed_path(options.full_shader)
    remember_managed_path(options.lite_shader)

    local profile, reason = select_profile()
    local shader_path = profile and selected_shader(profile) or nil
    if not profile or not shader_path then
        profile = nil
        shader_path = nil
    end

    if apply_route(profile, shader_path) and reason then
        msg.debug("FlexAgX route: " .. tostring(reason))
    end
end

schedule_reconcile = function()
    if reconcile_pending then
        return
    end
    reconcile_pending = true
    mp.add_timeout(0, function()
        reconcile_pending = false
        reconcile()
    end)
end

local function bump_reset()
    next_reset_epoch()
    schedule_reconcile()
end

mp.observe_property("video-target-params", "native", schedule_reconcile)
mp.observe_property("video-out-params", "native", schedule_reconcile)
mp.observe_property("video-params", "native", schedule_reconcile)
mp.observe_property("glsl-shaders", "native", schedule_reconcile)
mp.observe_property("glsl-shader-opts", "native", schedule_reconcile)
mp.observe_property("speed", "number", function()
    schedule_reconcile()
end)

mp.register_event("file-loaded", function()
    next_reset_epoch()
    schedule_reconcile()
end)
mp.register_event("seek", function()
    if options.reset_on_seek then
        next_reset_epoch()
    end
    schedule_reconcile()
end)
mp.register_event("playback-restart", bump_reset)

mp.register_script_message("flexagx-profile", function(profile)
    profile = lower(profile)
        if profile ~= "full" and profile ~= "lite"
            and profile ~= "off" then
        msg.error("flexagx-profile expects full, lite, or off")
        return
    end
    options.profile = profile
    bump_reset()
end)

mp.register_script_message("flexagx-reset", bump_reset)

schedule_reconcile()
