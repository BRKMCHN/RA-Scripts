-- @version 1.0
-- @description Import a Reconform EDL and create placeholder items.
-- @author RESERVOIR AUDIO / MrBrock, with AI.

--[[
  Imports a reconform EDL into REAPER.

  - While creating this, we used a Matchbox generated EDL.
  - Independent EDL frame rate interpretation.
  - Preserves current project FPS and timecode offset.
  - Creates items with placeholder takes.
  - Calculates position, source offset and duration.
  - Preserves original EDL entries in item notes.
  - Generates CID metadata. (Formated as seen in Vordio conversions)
  - Does not require SWS or other extensions.

  Supports non-drop-frame EDLs.
]]

------------------------------------------------------------
-- SETTINGS
------------------------------------------------------------

-- nil = use current REAPER project start timecode.
-- Alternatively, specify "10:00:00:00", for example.

local OLD_START_TC = nil
local NEW_START_TC = nil

local TRACK_NAME = "MATCHBOX RECONFORM"
local proj = 0

------------------------------------------------------------
-- HELPERS
------------------------------------------------------------

local function error_msg(msg)
    reaper.ShowMessageBox(msg, "RA - EDL Import", 0)
end

local function trim(str)
    return str:match("^%s*(.-)%s*$")
end

local function tc_to_frames(tc, nominal_fps)

    local h, m, s, f = tc:match(
        "^(%d+):(%d+):(%d+):(%d+)$"
    )

    if not h then return nil end

    h, m, s, f =
        tonumber(h), tonumber(m),
        tonumber(s), tonumber(f)

    if m >= 60 or s >= 60 or f >= nominal_fps then
        return nil
    end

    return ((h * 3600 + m * 60 + s)
        * nominal_fps) + f
end

local function normalize_fps(fps)

    if math.abs(fps - 23.976) < 0.01 then
        return 24000 / 1001
    elseif math.abs(fps - 29.97) < 0.01 then
        return 30000 / 1001
    elseif math.abs(fps - 59.94) < 0.01 then
        return 60000 / 1001
    end

    return fps
end

------------------------------------------------------------
-- SELECT EDL
------------------------------------------------------------

local retval, filename =
    reaper.GetUserFileNameForRead(
        "",
        "Select Matchbox Reconform EDL",
        ".edl"
    )

if not retval then return end

local file = io.open(filename, "r")

if not file then
    error_msg("Unable to open EDL.")
    return
end

local content = file:read("*a")
file:close()

------------------------------------------------------------
-- FRAME RATE PROMPT
------------------------------------------------------------

local project_fps = reaper.TimeMap_curFrameRate(proj)

local ok, input = reaper.GetUserInputs(
    "RA - Import Reconform EDL",
    1,
    "EDL baseline FPS:",
    string.format("%.3f", project_fps)
)

if not ok then return end

local fps = tonumber(input)

if not fps or fps <= 0 then
    error_msg("Invalid frame rate.")
    return
end

fps = normalize_fps(fps)

local nominal_fps = math.floor(fps + 0.5)

------------------------------------------------------------
-- DROP FRAME SAFETY
------------------------------------------------------------

for line in content:gmatch("[^\r\n]+") do

    local fcm = line:upper():match(
        "^%s*FCM:%s*(.-)%s*$"
    )

    if fcm and fcm ~= "NON-DROP FRAME" then
        error_msg(
            "This version only supports non-drop-frame EDLs."
        )
        return
    end

end

------------------------------------------------------------
-- PROJECT TIMECODE ORIGIN
------------------------------------------------------------

local project_start_tc =
    reaper.format_timestr_pos(0, "", 5)

local old_start_tc =
    OLD_START_TC or project_start_tc

local new_start_tc =
    NEW_START_TC or project_start_tc

local old_origin_frames =
    tc_to_frames(old_start_tc, nominal_fps)

local new_origin_frames =
    tc_to_frames(new_start_tc, nominal_fps)

if not old_origin_frames or not new_origin_frames then
    error_msg(
        "Invalid timeline start timecode.\n\n" ..
        "OLD: " .. old_start_tc .. "\n" ..
        "NEW: " .. new_start_tc
    )
    return
end

------------------------------------------------------------
-- PARSE EDL
------------------------------------------------------------

local events = {}
local current_event = nil

for line in content:gmatch("[^\r\n]+") do

    local event_id, reel, channel, transition, rest =
        line:match(
            "^%s*(%d+)%s+(.-)%s+(%S+)%s+(%S+)%s+(.+)$"
        )

    local timecodes = {}

    if event_id then

        for tc in rest:gmatch(
            "%d+:%d%d:%d%d:%d%d"
        ) do

            timecodes[#timecodes + 1] = tc

        end

    end

    if event_id and #timecodes == 4 then

        current_event = {
            id = event_id,
            reel = trim(reel),
            channel = channel,
            transition = transition,

            src_in  = timecodes[1],
            src_out = timecodes[2],
            dst_in  = timecodes[3],
            dst_out = timecodes[4],

            name = trim(reel),
            source_file = trim(reel),

            notes = {line}
        }

        events[#events + 1] = current_event

    elseif current_event and line:match("^%s*%*") then

        current_event.notes[
            #current_event.notes + 1
        ] = line

        local clip_name =
            line:match("FROM CLIP NAME:%s*(.+)")

        local source_file =
            line:match("SOURCE FILE:%s*(.+)")

        if clip_name then
            current_event.name = trim(clip_name)
        end

        if source_file then
            current_event.source_file =
                trim(source_file)
        end

    end

end

if #events == 0 then
    error_msg("No valid EDL events found.")
    return
end

------------------------------------------------------------
-- CALCULATE TIMING
------------------------------------------------------------

local valid_events = {}
local skipped = 0

for _, event in ipairs(events) do

    local si = tc_to_frames(
        event.src_in, nominal_fps
    )

    local so = tc_to_frames(
        event.src_out, nominal_fps
    )

    local di = tc_to_frames(
        event.dst_in, nominal_fps
    )

    local do_ = tc_to_frames(
        event.dst_out, nominal_fps
    )

    if si and so and di and do_
        and so > si and do_ > di
        and event.transition == "C"
        and (so - si) == (do_ - di)
    then

        event.position =
            (di - new_origin_frames) / fps

        event.start_offset =
            (si - old_origin_frames) / fps

        event.length =
            (do_ - di) / fps

        event.absolute_position = di / fps
        event.absolute_source = si / fps

        valid_events[#valid_events + 1] = event

    else

        skipped = skipped + 1

    end

end

if #valid_events == 0 then
    error_msg("No valid cut events to import.")
    return
end

------------------------------------------------------------
-- CREATE TRACK AND ITEMS
------------------------------------------------------------

reaper.Undo_BeginBlock2(proj)
reaper.PreventUIRefresh(1)

local track_index = reaper.CountTracks(proj)

reaper.InsertTrackAtIndex(track_index, true)

local track = reaper.GetTrack(proj, track_index)

reaper.GetSetMediaTrackInfo_String(
    track, "P_NAME", TRACK_NAME, true
)

-- Track timebase: time
reaper.SetMediaTrackInfo_Value(
    track, "C_BEATATTACHMODE", 0
)

reaper.SelectAllMediaItems(proj, false)

local missing_sources = 0

for _, event in ipairs(valid_events) do

    local item = reaper.AddMediaItemToTrack(track)

    reaper.SetMediaItemInfo_Value(
        item, "D_POSITION", event.position
    )

    reaper.SetMediaItemInfo_Value(
        item, "D_LENGTH", event.length
    )

    reaper.SetMediaItemInfo_Value(
        item, "B_LOOPSRC", 0
    )

    -- Disable automatic fades
    reaper.SetMediaItemInfo_Value(
        item, "D_FADEINLEN_AUTO", 0
    )

    reaper.SetMediaItemInfo_Value(
        item, "D_FADEOUTLEN_AUTO", 0
    )

    reaper.SetMediaItemInfo_Value(
        item, "D_FADEINLEN", 0
    )

    reaper.SetMediaItemInfo_Value(
        item, "D_FADEOUTLEN", 0
    )

    -- Explicit item timebase: time
    reaper.SetMediaItemInfo_Value(
        item, "C_BEATATTACHMODE", 0
    )

    --------------------------------------------------------
    -- PLACEHOLDER TAKE
    --------------------------------------------------------

    local take = reaper.AddTakeToMediaItem(item)

    local source =
        reaper.PCM_Source_CreateFromType("EMPTY")

    if source then
        reaper.SetMediaItemTake_Source(take, source)
    else
        missing_sources = missing_sources + 1
    end

    reaper.GetSetMediaItemTakeInfo_String(
        take, "P_NAME", event.name, true
    )

    reaper.SetMediaItemTakeInfo_Value(
        take, "D_PLAYRATE", 1.0
    )

    reaper.SetMediaItemTakeInfo_Value(
        take, "D_STARTOFFS", event.start_offset
    )

    --------------------------------------------------------
    -- ITEM NOTES / CID
    --------------------------------------------------------

    local cid = string.format(
        "CID:%.8f|%.8f|%.8f|%s",
        event.absolute_position,
        event.absolute_source,
        event.length,
        event.source_file
    )

    local notes = table.concat(event.notes, "\n")
        .. "\n" .. cid

    reaper.GetSetMediaItemInfo_String(
        item, "P_NOTES", notes, true
    )

    reaper.SetMediaItemSelected(item, true)

    reaper.UpdateItemInProject(item)

end

------------------------------------------------------------
-- FINISH
------------------------------------------------------------

reaper.PreventUIRefresh(-1)

reaper.TrackList_AdjustWindows(false)
reaper.UpdateArrange()

reaper.Undo_EndBlock2(
    proj, "RA - Import Matchbox Reconform EDL", -1
)

reaper.ShowConsoleMsg(
    "\nRA - Matchbox EDL Import\n" ..
    "------------------------\n" ..
    string.format("EDL FPS: %.8f\n", fps) ..
    string.format("Project FPS: %.8f\n", project_fps) ..
    "OLD start TC: " .. old_start_tc .. "\n" ..
    "NEW start TC: " .. new_start_tc .. "\n" ..
    "Imported events: " .. #valid_events .. "\n" ..
    "Skipped events: " .. skipped .. "\n" ..
    "Unavailable placeholder sources: " ..
        missing_sources .. "\n"
)
