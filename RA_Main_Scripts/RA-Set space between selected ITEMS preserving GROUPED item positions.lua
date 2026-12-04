-- @description Set space between selected ITEMS preserving GROUPED item positions
-- @version 2.0
-- @author Reservoir Audio / MrBrock with AI

local r = reaper
if not r.ImGui_CreateContext then
    r.ShowMessageBox("ReaImGui is required. Install it via ReaPack.", "Missing extension", 0)
    return
end
if r.CountSelectedMediaItems(0) == 0 then return end

local SECTION = "RA_SpaceGroupedItems"
local KEY = "LastGapMilliseconds"
local DEFAULT_MS = 1000
local MAX_MS = 9999 * 3600000 + 3599999
local ctx = r.ImGui_CreateContext("RA - Space Between Item Groups")
local launch_project = r.EnumProjects(-1, "")

local function clamp(value, lo, hi)
    return math.max(lo, math.min(hi, math.floor(value)))
end

local function load_last()
    local value = tonumber(r.GetExtState(SECTION, KEY))
    if not value or value ~= value or value < 0 or value > MAX_MS then
        return DEFAULT_MS
    end
    return math.floor(value)
end

local h, m, s, ms
local function set_total(total)
    total = clamp(total, 0, MAX_MS)
    h = total // 3600000
    m = (total // 60000) % 60
    s = (total // 1000) % 60
    ms = total % 1000
end

local function get_total()
    return h * 3600000 + m * 60000 + s * 1000 + ms
end

set_total(load_last())

-- Original grouping and spacing logic (only the undo block location changed).
local function apply_gap(gap)
    -- Collect selected items and group them by I_GROUPID
    local item_count = reaper.CountSelectedMediaItems(0)
    if item_count == 0 then return false end

    reaper.Undo_BeginBlock()

    local group_map = {}
    local chunks = {}
    local seen = {}

    for i = 0, item_count - 1 do
        local item = reaper.GetSelectedMediaItem(0, i)
        if not seen[item] then
            local group_id = reaper.GetMediaItemInfo_Value(item, "I_GROUPID")
            local key = group_id > 0 and tostring(group_id) or ("single_" .. tostring(item))

            if not group_map[key] then
                group_map[key] = {
                    group_id = group_id,
                    items = {},
                    min_pos = math.huge,
                    max_end = -math.huge
                }
                table.insert(chunks, group_map[key])
            end

            local pos = reaper.GetMediaItemInfo_Value(item, "D_POSITION")
            local len = reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
            local item_end = pos + len

            table.insert(group_map[key].items, {
                item = item,
                pos = pos,
                len = len,
                offset = 0 -- to be calculated
            })

            group_map[key].min_pos = math.min(group_map[key].min_pos, pos)
            group_map[key].max_end = math.max(group_map[key].max_end, item_end)
            seen[item] = true

            -- Add other items in same group if grouped
            if group_id > 0 then
                for j = 0, item_count - 1 do
                    local other = reaper.GetSelectedMediaItem(0, j)
                    if not seen[other] then
                        local other_gid = reaper.GetMediaItemInfo_Value(other, "I_GROUPID")
                        if other_gid == group_id then
                            local opos = reaper.GetMediaItemInfo_Value(other, "D_POSITION")
                            local olen = reaper.GetMediaItemInfo_Value(other, "D_LENGTH")
                            local oend = opos + olen

                            table.insert(group_map[key].items, {
                                item = other,
                                pos = opos,
                                len = olen,
                                offset = 0
                            })

                            group_map[key].min_pos = math.min(group_map[key].min_pos, opos)
                            group_map[key].max_end = math.max(group_map[key].max_end, oend)
                            seen[other] = true
                        end
                    end
                end
            end

            -- Calculate offsets for items in this chunk
            for _, entry in ipairs(group_map[key].items) do
                entry.offset = entry.pos - group_map[key].min_pos
            end
        end
    end

    -- Sort chunks by start position
    table.sort(chunks, function(a, b)
        return a.min_pos < b.min_pos
    end)

    -- Move chunks into new positions with gap
    local cursor = chunks[1] and chunks[1].min_pos or 0
    for _, chunk in ipairs(chunks) do
        for _, entry in ipairs(chunk.items) do
            local new_pos = cursor + entry.offset
            reaper.SetMediaItemInfo_Value(entry.item, "D_POSITION", new_pos)
        end
        local chunk_len = chunk.max_end - chunk.min_pos
        cursor = cursor + chunk_len + gap
    end

    reaper.UpdateArrange()
    reaper.Undo_EndBlock("Space grouped item chunks", -1)
    return true
end

local function number_field(label, value, maximum, width)
    r.ImGui_BeginGroup(ctx)
    r.ImGui_Text(ctx, label)
    r.ImGui_SetNextItemWidth(ctx, width)
    local changed, new_value = r.ImGui_InputInt(ctx, "##" .. label, value, 0, 0)
    r.ImGui_EndGroup(ctx)
    if changed then return clamp(new_value, 0, maximum) end
    return value
end

local function loop()
    local apply, cancel = false, false
    local visible, open = r.ImGui_Begin(ctx, "Space Between Item Groups", true,
        r.ImGui_WindowFlags_AlwaysAutoResize() | r.ImGui_WindowFlags_NoCollapse())

    if visible then
        h = number_field("Hours", h, 9999, 76)
        r.ImGui_SameLine(ctx)
        m = number_field("Minutes", m, 59, 76)
        r.ImGui_SameLine(ctx)
        s = number_field("Seconds", s, 59, 76)
        r.ImGui_SameLine(ctx)
        ms = number_field("Milliseconds", ms, 999, 100)

        -- Align the adjustment buttons with the right edge of the ms field.
        local ms_right = r.ImGui_GetItemRectMax(ctx)
        local row_x, row_y = r.ImGui_GetCursorScreenPos(ctx)
        local padding_x = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_FramePadding())
        local spacing_x = r.ImGui_GetStyleVar(ctx, r.ImGui_StyleVar_ItemSpacing())
        local minus_width = math.ceil(r.ImGui_CalcTextSize(ctx, "-50 ms")) + 2 * padding_x
        local plus_width = math.ceil(r.ImGui_CalcTextSize(ctx, "+50 ms")) + 2 * padding_x
        local buttons_width = minus_width + spacing_x + plus_width
        r.ImGui_SetCursorScreenPos(ctx, math.max(row_x, ms_right - buttons_width), row_y)

        if r.ImGui_Button(ctx, "-50 ms", minus_width) then set_total(get_total() - 50) end
        r.ImGui_SameLine(ctx)
        if r.ImGui_Button(ctx, "+50 ms", plus_width) then set_total(get_total() + 50) end

        r.ImGui_Text(ctx, string.format("Gap: %02d:%02d:%02d.%03d", h, m, s, ms))
        r.ImGui_Separator(ctx)

        if r.ImGui_Button(ctx, "Recall last") then set_total(load_last()) end
        r.ImGui_SameLine(ctx)
        if r.ImGui_Button(ctx, "Reset") then set_total(DEFAULT_MS) end
        r.ImGui_SameLine(ctx)
        cancel = r.ImGui_Button(ctx, "Cancel")
        r.ImGui_SameLine(ctx)
        apply = r.ImGui_Button(ctx, "Apply")

        -- Restrict shortcuts to the focused window.
        if r.ImGui_IsWindowFocused(ctx) then
            if r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Escape(), false) then
                cancel = true
            end
            if r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_Enter(), false) or
               r.ImGui_IsKeyPressed(ctx, r.ImGui_Key_KeypadEnter(), false) then
                apply = true
            end
        end
        r.ImGui_End(ctx)
    end

    if cancel or not open then return end
    if apply then
        -- Never accidentally operate on a different project tab.
        if r.EnumProjects(-1, "") ~= launch_project then
            r.ShowMessageBox("Return to the original project tab before applying.", "Space Between Item Groups", 0)
        else
            local total = get_total()
            if apply_gap(total / 1000) then
                r.SetExtState(SECTION, KEY, tostring(total), true)
                return
            end
            r.ShowMessageBox("Select the items to space before applying.", "Space Between Item Groups", 0)
        end
    end
    r.defer(loop)
end

r.defer(loop)

