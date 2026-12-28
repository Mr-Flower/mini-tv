-- Mini TV: series menu, resume, volume and subtitles, drawn on top of mpv.
-- Sizes are in pixels of an 800x480 screen; a larger window has more room, see DESIGN.md.
local mp = require "mp"
local msg = require "mp.msg"
local utils = require "mp.utils"
local assdraw = require "mp.assdraw"

local ROOT = os.getenv("MINITV_DIR") or ""
local PC = os.getenv("MINITV_PC")       -- PC version: its own keys, full screen
local STATE = os.getenv("MINITV_STATE") or "state.json"
local PHOTOS = STATE:match("^(.*/)") or ""     -- the last frame of link series and channels is kept next to the state

local VIDEO = {}
for e in ("mkv mp4 avi m4v mov webm ts m2ts mpg mpeg wmv flv ogm"):gmatch("%S+") do VIDEO[e] = true end
-- Track languages: files use either two or three letters
local CODE = {
    ita = "it", eng = "en", jpn = "ja", fre = "fr", fra = "fr", ger = "de", deu = "de", spa = "es", por = "pt",
}
local LANGUAGES = dofile(mp.find_config_file("languages.lua"))
for i = 2, #LANGUAGES do setmetatable(LANGUAGES[i], { __index = LANGUAGES[1] }) end
local T = LANGUAGES[1]                  -- texts in the current language

local MENU_BACK, MENU_WARN = 15, 5      -- seconds without input before returning to the episode
local HOLD, HOLD_OFF = 0.4, 2           -- long press, and how long it takes to turn off
-- "Are you still watching?": after some episodes in a row with no input or, for a live channel, some hours (1 to 3, chosen with T; 0, the default, is never).
local TEST = tonumber(os.getenv("MINITV_ASK") or "")     -- the tests shorten the seconds
local HOUR, ASK_OFF = TEST or 3600, TEST or 60     -- the last one: no answer, turns off
local RETRY, RETRY_FOR = 3, 600         -- a link that drops is opened again every few seconds, for ten minutes
local STALL, STEADY = 30, 60            -- stuck this long, a link counts as dropped; playing this long, it is fine again
local BACK, LONG_PAUSE = 5, 60          -- seconds repeated when resuming, after a pause at least this long

local shows = {}                        -- { id =, name =, dir =, eps = { relative paths or links }, titles = { [link] = title }, live =, film = }
local saved = { series = {} }            -- position, duration, subtitles and audio of each series
local mode = "menu"                     -- menu, play, pause, off
local at, sel = nil, 1                  -- series being played (id) and selected menu row
local pick                              -- episode chosen in the menu but not confirmed yet
local from_play = false                 -- the menu was opened during an episode
local loaded, ready = nil, false        -- loaded file, and whether its position can be trusted
local note, toast = nil, nil
local vol_t, toast_t, sub_t, idle_t, off_t, seek_t = 0, 0, 0, 0, 0, 0
local kind, subs, sub_at = "sub", {}, 1      -- open panel: "sub" (subtitles), "audio" or "language"
local series_down, was_paused, vol_down, vol_long    -- when each knob was pressed
local slide = 0                         -- how many rows the menu still has to move
local cut_path, cut_t, cut_n            -- where the last link was cut off, and how many times in a row
local lost_t, next_t                    -- when a link that was playing dropped, and when the next episode started by itself
local moved_p, moved_t = nil, 0         -- last position seen, and when it last changed
local touched, alone = mp.get_time(), 0     -- last time a knob or a key was used, and episodes finished since then
local help                              -- the keys are on screen: the mode H was pressed in
local asked_t                           -- when "Are you still watching?" appeared
local opened_t, paused_t = 0, nil            -- when the file was opened, and when the pause started

-- Names -----------------------------------------------------------------------------------------------

-- Natural order: episode 2 comes before episode 10.
local function key(s)
    return (s:lower():gsub("%d+", function(d) return ("0"):rep(12 - #d) .. d end))
end
local function natural(a, b) return key(a) < key(b) end

local function last(s, pattern)
    local from, a, b, c, d = 1
    while true do
        local i, j, x, y = s:find(pattern, from)
        if not i then return a, b, c, d end
        a, b, c, d, from = i, j, x, y, j + 1
        if pattern:sub(1, 1) == "^" then return a, b, c, d end
    end
end

local function plain(name)
    name = name:gsub("%b[]", " ")
    if not name:find(" ") then name = name:gsub("[._]", " ") end
    return name
end

-- Cuts a title where the details of the video file begin.
local function trim(title)
    for _, junk in ipairs { "%(?%d%d%d%d?p", "[Bb][Ll][Uu]%-?[Rr]ay", "%f[%a]WEB", "%f[%a][xXhH]%.?26[45]", "%f[%a]BD[Rr]ip", "%f[%a]DVD" } do
        local i = title:find(junk)
        if i then title = title:sub(1, i - 1) end
    end
    return (title:gsub("^[%s%-_:./]+", ""):gsub("[%s%-_:.]+$", ""))
end

-- Gets the label ("S01E05") and, if there is one, the title from a file path.
local function describe(path, is_title)
    local folder, name = "", path
    if not is_title then
        folder, name = path:match("^(.-)([^/]+)$")
        name = name:gsub("%.%w+$", "")
    end
    name = plain(name)
    local _, stop, s, e = last(name, "[Ss](%d+)%s*[Ee](%d+)")
    if not stop then _, stop, s, e = last(" " .. name .. " ", "%D(%d%d?)x(%d%d%d?)%D") if stop then stop = stop - 2 end end
    if not stop then
        -- Also "Épisode", "Capítulo" and "Folge"
        for _, p in ipairs { "[Ee]pisodio%s*(%d+)", "pisode%s*(%d+)", "[Cc]ap%S-tulo%s*(%d+)", "[Ff]olge%s*(%d+)", "%f[%a][Ee]p?%.?%s*(%d+)", "%-%s*(%d+)%f[%D]", "^%s*(%d+)%f[%D]", "%s(%d+)%s*$" } do
            _, stop, e = last(name, p)
            if stop then break end
        end
        for _, p in ipairs { "[Ss]eason", "[Ss]tagione", "[Ss]aison", "[Tt]emporada", "[Ss]taffel" } do s = s or folder:match(p .. "%s*(%d+)") end
    end
    if not stop then return name end
    local title = trim(name:sub(stop + 1))
    local function num(d) return math.min(tonumber(d), 99999) end     -- huge numbers would stop Lua 5.2
    local label = s and ("S%02dE%02d"):format(num(s), num(e)) or T.episode:format(num(e))
    return label, title ~= "" and title or nil
end

local function is_link(s) return s:find("^%a[%w+.-]*://") ~= nil end

-- Label and title of episode i of a series.
local function episode(x, i)
    local e = x.eps[i]
    if x.live then return T.live end
    if x.film then return x.name end
    if not is_link(e) then return describe(e) end
    if x.titles[e] then
        local label, title = describe(x.titles[e], true)
        if label ~= x.titles[e] then return label, title end
        return T.episode:format(i), label
    end
    local file = e:gsub("[?#].*$", ""):match("[^/]*$"):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    local label, title = describe(file)
    if label:find("^S%d+E%d+$") then return label, title end
    return T.episode:format(i)     -- names like 64433.mkv say nothing
end

-- State on disk ---------------------------------------------------------------------------------------

local function load_state()
    local f = io.open(STATE, "r")
    if not f and not utils.file_info(STATE) then return end
    local data = f and utils.parse_json(f:read("*a") or "")
    if f then f:close() end
    if type(data) == "table" and type(data.serie) == "table" then     -- written by version 0.1.0
        data.series, data.last, data.serie, data.ultima = data.serie, data.ultima, nil, nil
        for _, m in pairs(data.series) do if type(m) == "table" then m.frame, m.foto = m.foto, nil end end
    end
    if type(data) == "table" and type(data.series) == "table" then
        saved = data
        for id, m in pairs(saved.series) do     -- a value of the wrong type would stop the program at every start
            if type(m) == "table" then
                m.t, m.dur = tonumber(m.t) or 0, tonumber(m.dur)
                if type(m.file) ~= "string" then m.file = nil end
                if type(m.frame) ~= "string" then m.frame = nil end
            else saved.series[id] = nil end
        end
        -- An empty table is read back as a list, and a list is saved without the series names.
        if not next(saved.series) then saved.series = {} end
    else
        os.rename(STATE, STATE .. ".bad")       -- the next save would destroy it
        msg.warn("Unreadable state, starting from scratch. The old one is now " .. STATE .. ".bad")
    end
end

-- Writes to a separate file, then renames it: after a power cut the previous file is still good.
local save_failed = false
local function save_state()
    saved.volume = mp.get_property_number("volume")
    local f, err = io.open(STATE .. ".new", "w")
    if f then
        local ok = f:write(utils.format_json(saved))
        ok = f:close() and ok
        if ok then ok, err = os.rename(STATE .. ".new", STATE) end
        if ok then return end
    end
    msg.error("Position not saved: " .. tostring(err))
    if not save_failed then save_failed, toast, toast_t = true, T.not_saved, 6 end      -- said once
end

-- Series ----------------------------------------------------------------------------------------------

local function collect(dir, rel, eps, lists, depth)
    for _, f in ipairs(utils.readdir(dir, "files") or {}) do
        local ext = (f:match("%.(%w+)$") or ""):lower()
        if f:find("^%.") then -- hidden files and copies in progress
        elseif VIDEO[ext] then eps[#eps + 1] = rel .. f
        elseif ext == "m3u" or ext == "m3u8" then lists[#lists + 1] = rel .. f end
    end
    if depth == 0 then return end
    for _, d in ipairs(utils.readdir(dir, "dirs") or {}) do
        if not d:find("^%.") then collect(dir .. "/" .. d, rel .. d .. "/", eps, lists, depth - 1) end
    end
end

-- Reads the links of an .m3u file: { url =, title = }. A link to a video file is an episode, any other is a channel (.ts too, used by live streams).
local LINKS = { http = true, https = true, rtsp = true, rtmp = true, rtmps = true }
local function read_list(path, eps, live)
    local f = io.open(path, "r")
    if not f then return end
    local title
    for line in f:lines() do
        line = line:gsub("^\239\187\191", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if line:find("^#EXTINF") then
            title = line:gsub('"[^"]*"', ""):match(",%s*(.+)$")
        elseif line ~= "" and not line:find("^#") then
            if LINKS[(line:match("^(%a+)://") or ""):lower()] then
                local ext = (line:gsub("[?#].*$", ""):match("%.(%w+)$") or ""):lower()
                local to = VIDEO[ext] and ext ~= "ts" and eps or live
                to[#to + 1] = { url = line, title = title }
            end
            title = nil
        end
    end
    f:close()
end

local function index_of(id)
    for i, x in ipairs(shows) do if x.id == id then return i end end
end

local names = {}    -- names already used in the menu, with the last number added to each

-- Adds to the menu a series (videos and links to episodes) and the channels found in the same folder.
local function add(name, dir, eps, lists, film)
    table.sort(eps, natural)
    table.sort(lists, natural)
    local links, live, titles = {}, {}, {}
    for _, f in ipairs(lists) do read_list(dir .. "/" .. f, links, live) end
    local seen = {}
    for _, e in ipairs(links) do    -- a repeated link would make the series go round in circles
        if not seen[e.url] then seen[e.url], eps[#eps + 1], titles[e.url] = true, e.url, e.title end
    end
    local function put(x)
        local base = x.name
        local n = names[base] or 0
        while names[x.name] do n = n + 1 x.name = base .. " " .. n end
        names[base] = math.max(n, 1)
        names[x.name] = names[x.name] or 1
        x.id = x.film and x.eps[1] or x.name     -- what the state is saved under: the name of a film can change when others arrive
        shows[#shows + 1] = x
    end
    if #eps > 0 then put { name = name, dir = dir, eps = eps, titles = titles, film = film } end
    for _, c in ipairs(live) do
        put { name = #live == 1 and #eps == 0 and name or c.title or name, dir = dir, eps = { c.url }, live = true }
    end
end

local function scan()
    local chosen = shows[sel] and shows[sel].id
    shows, names = {}, {}
    -- Right in the chosen folder: videos numbered like S01E05 make up a single series, any other is a film,
    -- each .m3u is an entry of its own.
    local videos, films, loose, lists = {}, {}, {}, {}
    collect(ROOT, "", videos, lists, 0)
    table.sort(videos, natural)
    for _, f in ipairs(videos) do
        local to = describe(f):find("^S%d+E%d+$") and loose or films
        to[#to + 1] = f
    end
    if #loose > 0 then add(ROOT:match("([^/]+)$") or ROOT, ROOT, loose, {}) end
    for _, d in ipairs(utils.readdir(ROOT, "dirs") or {}) do
        if not d:find("^%.") then
            local eps, more = {}, {}
            collect(ROOT .. "/" .. d, "", eps, more, 2)
            add(d, ROOT .. "/" .. d, eps, more)
        end
    end
    -- Lists and films last, so that they never take the name of a folder: the position is saved under it.
    for _, f in ipairs(lists) do add(f:gsub("%.%w+$", ""), ROOT, {}, { f }) end
    for _, f in ipairs(films) do
        local name = f:gsub("%.%w+$", "")
        local title = trim(plain(name))
        add(title ~= "" and title or name, ROOT, { f }, {}, true)
    end
    table.sort(shows, function(a, b) return natural(a.name, b.name) end)
    if not index_of(chosen) then pick = nil end
    sel = index_of(chosen) or math.max(1, math.min(sel, #shows))
end

local function memory(x)
    local m = saved.series[x.id]
    if not m then m = { t = 0 } saved.series[x.id] = m end
    return m
end

-- Episode the series has reached; if the file is gone, the first one after it.
local function current(x)
    local m = memory(x)
    if m.file then
        for i, f in ipairs(x.eps) do if f == m.file then return i, m.t or 0 end end
        local k = key(m.file)
        for i, f in ipairs(x.eps) do
            if key(f) > k and not is_link(f) and not is_link(m.file) then return i, 0 end
        end
    end
    return 1, 0
end

-- Episode shown in the menu: the one chosen by turning the volume knob, or the one the series has reached.
local function shown(x)
    local i, t = current(x)
    for n, e in ipairs(x.eps) do if e == pick and n ~= i then return n, 0 end end
    return i, t
end

local function playing() return at and shows[index_of(at) or 0] end

-- Black bars ------------------------------------------------------------------------------------------

-- Some 4:3 series come in a 16:9 frame with black bars at the sides. On a screen of another shape those would add up
-- to the bars above and below, so they are cropped. The picture is never stretched.
local bar, bar_n, bar_t = nil, 0, 0     -- narrowest bar seen in this file, frames checked, and when to check again

local function crop(w, h, n)
    mp.set_property("video-crop", n and ("%dx%d+%d+0"):format(w - 2 * n, h, n) or "")
    if n then bar_n = math.huge end     -- from now on frames are read without bars: nothing left to check
end

local function no_crop()
    bar, bar_n, bar_t = nil, 0, 0
    crop()
end

-- How the picture fits the screen, chosen with Z for each series or channel: auto (whole, without black bars at the
-- sides), original (untouched), fill (cut to cover the screen), stretch (distorted to cover the screen).
local SCALES = { "auto", "original", "fill", "stretch" }
local function set_scale(x)
    local m = memory(x)
    local c = m.crop
    mp.set_property_number("panscan", m.scale == "fill" and 1 or 0)
    mp.set_property_bool("keepaspect", m.scale ~= "stretch")
    if type(c) == "table" and type(c.n) == "number" and m.scale ~= "original" and c.file == mp.get_property("path")
        and c.w == mp.get_property_number("current-tracks/video/demux-w") and c.h == mp.get_property_number("current-tracks/video/demux-h") then
        crop(c.w, c.h, c.n)
    else crop() end
end

-- Width of the black bar found on both sides of the current frame, or nil if the frame is too dark to tell.
local function side_bar(frame)
    local function lit(x)      -- share of the column that is not black
        local on, rows = 0, 0
        for y = math.floor(frame.h / 40), frame.h - 1, math.ceil(frame.h / 20) do
            local b, g, r = frame.data:byte(y * frame.stride + x * 4 + 1, y * frame.stride + x * 4 + 3)
            rows = rows + 1
            if math.max(r, g, b) > 40 then on = on + 1 end
        end
        return on / rows
    end
    local function black(x) return lit(x) == 0 end
    local n, limit = 0, math.floor(frame.w / 4)
    while n < limit and black(n) and black(frame.w - 1 - n) do n = n + 1 end
    if n >= limit then return end
    -- A real bar ends in a straight edge, lit along most of its height; a title on a black background does not.
    if n > frame.w / 12 and (lit(n + 4) < 0.6 or lit(frame.w - 5 - n) < 0.6) then return end
    return n
end

-- Twenty frames, two seconds apart, decide for the first episode: some 16:9 ones open with old 4:3 footage. For the next ones a single frame with the same bars is enough.
local function check_bars(x)
    local v = mp.get_property_native("video-params")
    if not v or not v.w then return end
    if v.w / v.h < 1.5 or math.abs((v.par or 1) - 1) > 0.01 then bar_n = math.huge return end
    local frame = mp.command_native({ name = "screenshot-raw", flags = "video" })
    local n = frame and frame.w == v.w and frame.h == v.h and side_bar(frame)
    bar_t = mp.get_time() + (n and bar_n < 20 and 2 or 5)
    if not n then return end
    bar, bar_n = math.min(bar or n, n), bar_n + 1
    local m, shape = memory(x), (v.w - 2 * bar) / v.h
    local c = m.crop
    if shape > 1.42 then
        m.crop, bar_n = nil, math.huge      -- the picture reaches the sides
    elseif shape > 1.28 and (bar_n >= 20 or type(c) == "table" and c.w == v.w and c.h == v.h and math.abs(n - (c.bar or -9)) <= 2) then
        -- Two more pixels hide the blurred edge. In multiples of 4: with an odd crop mpv crashes when it saves a frame.
        m.crop = { w = v.w, h = v.h, bar = bar, n = math.ceil((bar + 2) / 4) * 4, file = mp.get_property("path") }
        crop(v.w, v.h, m.crop.n)
    end
end

-- Playback --------------------------------------------------------------------------------------------

local opened     -- series the loaded file was opened for: while it loads, the menu may already be on another one
local function open(x, paused, back)
    opened = x
    local i, t = shown(x)
    t = math.max(0, t - (back or 0))
    local path = is_link(x.eps[i]) and x.eps[i] or x.dir .. "/" .. x.eps[i]
    if path ~= loaded or back and not ready then
        loaded, ready, opened_t = path, false, mp.get_time()
        sub_t = 0       -- the list of tracks belonged to the other file
        no_crop()
        mp.set_property("start", t > 0 and tostring(t) or "none")   -- a live stream starts from now, not from zero
        mp.set_property("sid", "auto")
        mp.set_property("aid", "auto")
        mp.commandv("loadfile", path)
    else
        set_scale(x)    -- the same link can be in two series
        if back then mp.commandv("seek", t, "absolute+exact") end
    end
    mp.set_property_bool("pause", paused)
end

-- A channel name comes from the .m3u file and may contain slashes
local function photo(x)
    return PHOTOS .. x.name:gsub("[/%%%c]", function(c) return ("%%%02X"):format(c:byte()) end) .. ".jpg"
end

local preview = mp.add_timeout(0.25, function()
    local x = shows[sel]
    if mode ~= "menu" or not x then return end
    local i, t = shown(x)
    local e = x.eps[i]
    if not is_link(e) then return open(x, true) end
    if e == loaded then return end
    -- A link is slow to open: the saved frame is shown instead, if it belongs to this episode.
    local saved_frame = memory(x).frame == e and utils.file_info(photo(x))
    -- A note means the link has just failed: do not retry on our own.
    if t > 0 and not saved_frame and not note then return open(x, true) end
    loaded, ready, opened = nil, false, x
    if saved_frame and (t > 0 or x.live) then
        no_crop()
        mp.set_property("start", "none")
        mp.set_property_bool("pause", true)
        -- With a silent track, so that the audio output stays awake (see mpv.conf)
        -- aid is not one of the options: mpv would put the choice made for another series back after the photo
        mp.set_property("aid", "auto")
        mp.command_native({ name = "loadfile", url = photo(x), options = { ["audio-files-append"] = "av://lavfi:anullsrc=r=48000" } })
    else
        mp.commandv("stop")
    end
end, true)

local function remember()
    local x = playing()
    if not x or x.live or not ready or (mode ~= "play" and mode ~= "pause") then return end
    local m, t = memory(x), mp.get_property_number("time-pos")
    if t then m.file, m.t, m.dur = x.eps[(current(x))], t, mp.get_property_number("duration") end
end

-- When you stop watching: the position and, for links, the frame to show in the menu.
local function store()
    remember()
    local x = playing()
    local e = x and ready and (mode == "play" or mode == "pause") and x.eps[(current(x))]
    if e and is_link(e) then
        save_state()    -- first the position, whatever happens to the frame
        memory(x).frame = mp.commandv("screenshot-to-file", photo(x), "video") and e or nil
    end
    save_state()
end

local function open_menu()
    store()
    asked_t = nil
    -- On a PC the menu is also the pause: it waits as long as needed, live channels included
    from_play, note, pick, sub_t, idle_t = mode == "play" and not PC, nil, nil, 0, 0
    if PC then paused_t = mp.get_time() end
    mode = "menu"
    local x = playing()
    if PC or not (x and x.live) then mp.set_property_bool("pause", true) end   -- on the TV a live stream keeps going behind the menu
    scan()
    sel = index_of(at) or sel
    preview:kill() preview:resume()
end

local function play(x)
    if at ~= x.id or lost_t and mp.get_time() - lost_t > RETRY_FOR then lost_t, next_t = nil, nil end
    local away = at ~= x.id or paused_t and mp.get_time() - paused_t > LONG_PAUSE
    at, saved.last, mode, note, pick = x.id, x.id, "play", nil, nil
    preview:kill()
    if x.live and paused_t and mp.get_time() - paused_t > 20 then loaded = nil end     -- jumps back to now
    paused_t, asked_t = nil, nil
    local m = memory(x)
    local i, t = current(x)
    m.file, m.t = x.eps[i], t
    open(x, false, away and not x.live and t > 0 and BACK or nil)
end

local function ask_after() return type(saved.ask) == "number" and saved.ask or 0 end

-- A pause with a question: the series knob resumes as usual.
local function ask()
    mode, paused_t, asked_t, sub_t = "pause", mp.get_time(), mp.get_time(), 0
    mp.set_property_bool("pause", true)
end

local retry = mp.add_timeout(RETRY, function()
    local x = playing()
    if mode == "play" and x and not loaded then open(x, false, not x.live and memory(x).t > 0 and BACK or nil) end
end, true)

-- Moves to the next episode; at the end of the series goes back to the first one and to the menu.
local function advance(broken)
    local path, was_ready, now = loaded, ready, mp.get_time()
    loaded, ready = nil, false
    scan()      -- a new episode may have arrived in the meantime
    local x = playing()
    if not x then return open_menu() end
    local m, i = memory(x), (current(x))
    local link = is_link(x.eps[i])
    -- When the network drops, mpv sees a normal end. Three times at the same point, each time
    -- after really playing the seconds that are repeated: the declared duration is what is wrong.
    local cut = link and not x.live and not broken and m.dur and m.t < m.dur - 30
    if cut or link and broken and not x.live then
        local again = cut_path == path
        local same = again and was_ready and now - opened_t >= BACK - 1 and math.abs(m.t - cut_t) < 1
        cut_n = same and cut_n + 1 or 1
        -- A new drop during the repeated seconds must not move the position back each time
        if again and m.t < cut_t and m.t > cut_t - BACK - 1 then m.t = cut_t end
        cut_path, cut_t = path, m.t
        cut = cut and cut_n < 3
    end
    if (x.live or cut or link and broken) and (lost_t and now - lost_t < RETRY_FOR or next_t and now - next_t < STEADY) then
        retry:kill() retry:resume()
        return
    end
    local f = broken and not link and path and io.open(path, "r")
    if f then f:close() end
    if x.live or cut or broken and not f then     -- the position stays where it was
        open_menu()
        from_play, lost_t, next_t = false, nil, nil
        note = not link and T.unreadable
            or broken and T.unreachable or T.interrupted
        return
    end
    if x.eps[i] ~= m.file then     -- deleted file: the one found, if any, is already the next
        local found = i > 1 or not is_link(m.file) and key(x.eps[1]) > key(m.file)
        i = found and i - 1 or #x.eps
    end
    local label = broken and episode(x, i)
    m.file, m.t, m.dur = x.eps[i + 1] or x.eps[1], 0, nil
    if broken or i == #x.eps then
        open_menu()
        from_play = false
        note = broken and T.skipped:format(label) or x.film and T.film_finished or T.finished
    else
        play(x)
        lost_t, next_t = nil, mp.get_time()     -- the network may have dropped while the end was playing from the cache
        alone = alone + 1
        if ask_after() > 0 and alone >= ask_after() then ask() else
            local next_label, title = episode(x, i + 1)
            toast, toast_t = next_label .. ", " .. (title or x.name), 4
        end
    end
    save_state()
end

mp.register_event("playback-restart", function()
    local x = playing()     -- a live stream can be a list pointing to another address
    ready = loaded ~= nil and (mp.get_property("path") == loaded or x ~= nil and x.live == true)
end)
local function ended(broken)
    if ready and not lost_t then lost_t = mp.get_time() end
    if mode == "play" then advance(broken) else loaded, ready = nil, false end
end
mp.register_event("end-file", function(e)
    if mode == "play" and not loaded then return end     -- the stuck file, ending while it waits to be opened again
    if e.reason == "eof" or e.reason == "error" then ended(e.reason == "error") end
end)

-- A server that keeps answering without sending anything new never ends the file: the position tells.
local function check_stall(now)
    if ready and now - opened_t > STEADY and now - moved_t < 1 then lost_t = nil end
    local p = mp.get_property_number("time-pos")
    if p ~= moved_p or mode ~= "play" or series_down or not loaded or not is_link(loaded) then moved_p, moved_t = p, now
    elseif now - moved_t >= STALL then
        moved_t = now
        ended(true)
    end
end

-- PC version: moving around ---------------------------------------------------------------------------

local function seek(secs)
    local x = playing()
    if mode ~= "play" and mode ~= "pause" or asked_t or x and x.live then return end
    mp.commandv("seek", secs, "relative+exact")
    seek_t, vol_t, toast_t = 2, 0, 0
end

-- Full screen applies to the monitor the window is on, and is remembered for next time:
-- the launcher restores it, because from here, while the window is opening, mpv can pick the wrong monitor.
local function full_screen()
    local on = not mp.get_property_bool("fullscreen")
    saved.monitor = on and (mp.get_property_native("display-names") or {})[1] or nil
    mp.set_property_bool("fullscreen", on)
    save_state()
end

-- The name must reach mpv well before full screen is asked for: together, it can still use the old one.
-- Never empty: on Wayland mpv would then go to the first monitor in its list.
local function follow_monitor()
    local name = (mp.get_property_native("display-names") or {})[1]
    if name and not mp.get_property_bool("fullscreen") then mp.set_property("fs-screen-name", name) end
end

local function change_scale()
    local x = playing()
    if mode ~= "play" and mode ~= "pause" or not x then return end
    local m, at_scale = memory(x), 1
    for i, s in ipairs(SCALES) do if s == m.scale then at_scale = i end end
    m.scale = SCALES[at_scale % #SCALES + 1]
    set_scale(x)
    toast, toast_t, sub_t, vol_t = T.picture:format(T.scales[m.scale]), 2, 0, 0
    save_state()
end

local function skip(d)
    if mode == "menu" or mode == "off" then return end
    scan()
    local x = playing()
    if not x then return end
    local now = current(x)
    if d > 0 and x.eps[now] ~= memory(x).file then now = now - 1 end     -- deleted episode: the one found is already the next
    local i = now + d
    if i > #x.eps or x.live then return end
    local m = memory(x)
    m.file, m.t, m.dur = x.eps[math.max(1, i)], 0, nil
    loaded, seek_t = nil, 0
    play(x)
    local label, title = episode(x, math.max(1, i))
    toast, toast_t = x.film and x.name or label .. ", " .. (title or x.name), 4
end

-- Subtitles, audio and language -----------------------------------------------------------------------

local PROP = { sub = "sid", audio = "aid" }
-- Version 0.1.0 saved the choices with their Italian names
local OLD = { Nessuno = "none", Italiano = "it", Inglese = "en", Francese = "fr", Spagnolo = "es", Tedesco = "de", Portoghese = "pt", Giapponese = "ja", Traccia = "track" }

-- Items of a panel. key is what gets saved: unlike the name, it does not depend on the language on screen.
local function tracks(what)
    local list, seen = {}, {}
    if what == "language" then
        for i, l in ipairs(LANGUAGES) do list[i] = { name = l.name, id = i, on = l == T } end
        return list
    end
    if what == "sub" then list[1] = { name = T.none, key = "none", id = "no" } end
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == what then
            local lang = CODE[t.lang] or t.lang
            -- The title of an audio track usually gives the format ("AC3 5.1"), not the language.
            local title = not (what == "audio" and T.languages[lang]) and t.title
            local key, name = title or lang or "track", title or T.languages[lang] or lang or T.track
            seen[key] = (seen[key] or 0) + 1
            if seen[key] > 1 then name, key = name .. " " .. seen[key], key .. " " .. seen[key] end
            list[#list + 1] = { name = name, key = key, id = t.id, on = t.selected }
        end
    end
    return list
end

-- A choice made for a series applies to all its episodes; otherwise the file decides.
mp.register_event("file-loaded", function()
    local x = opened
    if not x then return end
    set_scale(x)
    for what, prop in pairs(PROP) do
        local want = memory(x)[what]
        local id, old
        for _, s in ipairs(type(want) == "string" and tracks(what) or {}) do
            if s.key == want then id = s.id elseif s.key == want:gsub("^%a+", OLD) then old = s.id end
        end
        if id or old then mp.set_property(prop, id or old) end
    end
end)

local function open_tracks(what)
    kind, subs, sub_at = what, tracks(what), 1
    for i, s in ipairs(subs) do if s.on then sub_at = i end end
    sub_t, vol_t, toast_t, idle_t = 6, 0, 0, 0
end

local function turn_subs(d)
    sub_at = (sub_at - 1 + d) % #subs + 1
    sub_t, idle_t = 6, 0
    if kind == "language" then
        T, note = LANGUAGES[subs[sub_at].id], nil
        saved.language = T.code
        return save_state()
    end
    mp.set_property(PROP[kind], subs[sub_at].id)
    local x = playing()
    if x then memory(x)[kind] = subs[sub_at].key end
end

-- Drawing ---------------------------------------------------------------------------------------------
-- The rules are in DESIGN.md: two vertical lines, three text sizes, one surface, and a place for each kind of thing.

local W, H = 800, 480           -- size of the window in the units used below, never less than this
-- shortcut: chosen by eye for a 1440p monitor; make it a setting if it does not suit other monitors
local MAX_ZOOM = 2              -- the interface grows with the window up to this, so it is not huge on a large monitor
local EDGE, LEFT = 24, 56       -- where panels start, and where every text starts; the same on the other side
local ROW, STRIP, CARD, GAP = 54, 64, 136, 12     -- height of a row of a list, of a panel with one line and of one with three; space between two panels
local COLUMN, SIDE = 600, 380   -- least width of the menu and of the other lists
local LARGE, MEDIUM, SMALL = 44, 30, 22  -- text sizes
local larger = 1        -- on a tiny screen every text is this much larger
local TEXT, SOFT, INK, BLACK, WHITE = "F5F7F4", "C6C7B9", "17150D", "000000", "FFFFFF"   -- BGR
local FONT = "BPreplay"        -- only the bold is included: without \b1 the system picks another font
local LINE = 1.374      -- this font's line height relative to its size
local osd = mp.create_osd_overlay("ass-events")
local ruler = mp.create_osd_overlay("ass-events")
ruler.hidden, ruler.compute_bounds = true, true

local function alpha(a) return ("%02X"):format(math.floor((1 - a) * 255 + 0.5)) end
local function clamp(x, low, high) return math.max(low, math.min(high, x)) end

local function rect(x, y, w, h, r, color, a)
    local d = assdraw.ass_new()
    d:draw_start()
    if r > 0 then d:round_rect_cw(x, y, x + w, y + h, r) else d:rect_cw(x, y, x + w, y + h) end
    d:draw_stop()
    return ("{\\an7\\pos(0,0)\\bord0\\shad0\\1c&H%s&\\1a&H%s&}"):format(color, alpha(a)) .. d.text
end

local function style(px) return ("\\bord0\\shad0\\b1\\q2\\fn%s\\fs%.1f"):format(FONT, px * LINE * larger) end
local function escape(s) return (s:gsub("\\", "\\\226\129\160"):gsub("{", "\\{"):gsub("%c", " ")) end

-- y is the centre of the line; an: 4 left, 5 centre, 6 right.
local function text(s, x, y, px, color, an, a)
    return ("{\\an%d\\pos(%.1f,%.1f)%s\\1c&H%s&\\1a&H%s&}"):format(an or 4, x, y, style(px), color or TEXT, alpha(a or 1)) .. escape(s)
end

local widths = {}
local function width(s, px)
    if s == "" then return 0 end     -- it has no bounds, so it would be measured again at every redraw
    local k = px .. " " .. s
    if not widths[k] then
        ruler.data = ("{\\an7\\pos(0,0)%s}"):format(style(px)) .. escape(s)
        local b = ruler:update()
        if not b or not b.x1 then return 0 end
        -- What is wider than the window is measured only up to its edge: a quarter of the size tells the rest
        widths[k] = b.x1 < W - 2 and b.x1 or 4 * width(s, px / 4)
    end
    return widths[k]
end

-- A text that is a little too long shrinks, down to min; a longer one keeps its size and is cut.
local function measure(s, px, min, max)
    for size = px, min, -1 do
        if width(s, size) <= max then return s, size end
    end
    local ends = { 0 }      -- where each character ends: the cut falls between two of them
    for i = 1, #s do
        local after = s:byte(i + 1)
        if not after or after < 128 or after > 191 then ends[#ends + 1] = i end
    end
    local low, high = 1, #ends
    while high - low > 1 do
        local mid = math.floor((low + high) / 2)
        if width(s:sub(1, ends[mid]) .. "...", px) <= max then low = mid else high = mid end
    end
    return s:sub(1, ends[low]) .. "...", px
end
local fits = {}     -- the results, needed again at every redraw
local function fit(s, px, min, max)
    local k = table.concat({ px, min, max, s }, " ")
    if not fits[k] then
        local short, size = measure(s, px, min, max)
        if width(s, px) == 0 then return short, size end     -- could not be measured yet
        fits[k] = { short, size }
    end
    return fits[k][1], fits[k][2]
end

-- A list is as wide as its longest name needs, if the window has more room than the smallest one.
local function list_width(list, least)
    local w = least
    for _, x in ipairs(list) do w = math.max(w, width(x.name, MEDIUM) + 2 * (LEFT - EDGE)) end
    return math.min(w, W - 800 + least)
end

-- The chosen text: one that would be cut is shown whole instead: after a second it scrolls to its end and back.
local still, scrolling = {}, false      -- for each place, the text in it and since when
local WAIT, SPEED = 1, 80               -- seconds it stands still, units per second
local function chosen(out, place, s, y, px, min, max)
    local now, was = mp.get_time(), still[place]
    if not was or was.s ~= s or now - was.seen > 0.5 then was = { s = s, from = now } still[place] = was end
    was.seen = now
    local short, size = fit(s, px, min, max)
    local hidden = width(s, px) - max
    local gone = short ~= s and ((now - was.from) % (WAIT + 2 * hidden / SPEED) - WAIT) * SPEED or 0
    if gone <= 0 then out[#out + 1] = text(short, LEFT, y, size) return end
    scrolling = true
    if gone > hidden then gone = 2 * hidden - gone end      -- on the way back
    out[#out + 1] = ("{\\clip(%d,0,%d,%d)}"):format(LEFT, LEFT + max, H) .. text(s, LEFT - gone, y, px)
end

local function track(out, x, y, w, p)      -- y is the centre
    local h = 10
    p = clamp(p, 0, 1)
    out[#out + 1] = rect(x, y - h / 2, w, h, h / 2, WHITE, 0.28)
    if p > 0 then out[#out + 1] = rect(x, y - h / 2, math.max(h, w * p), h, h / 2, TEXT, 1) end
end
local function panel(out, x, y, w, h) out[#out + 1] = rect(x, y, w, h, 14, INK, 0.9) end
local function clock(s) s = math.max(0, math.floor(s)) return ("%02d:%02d"):format(math.floor(s / 60), s % 60) end

local function resize()
    local d = mp.get_property_native("osd-dimensions")
    W, H, widths, fits, larger = 800, 480, {}, {}, 1.12
    if d and d.h and d.h > 0 and d.w > 0 then
        local zoom = math.min(d.w / W, d.h / H)
        -- With the desktop at 200%, twice the pixels are the same size to the eye. Never below two thirds: a 4K TV is far away
        local scale = math.max(1, mp.get_property_number("display-hidpi-scale") or 1)
        local limit = MAX_ZOOM * scale
        if zoom >= 1.5 * scale then larger = 1 end
        zoom = math.max(math.min(zoom, limit), zoom * 2 / 3)
        W, H = d.w / zoom, d.h / zoom
    end
    osd.res_x, osd.res_y, ruler.res_x, ruler.res_y = W, H, W, H
end

-- The menu. The rows fill the height; when the series are more than those, they turn in a circle behind a still card,
-- otherwise they stay still and the card moves.
local function menu_rows()
    local room = H - 2 * EDGE - STRIP - GAP - CARD
    local rows = math.floor(room / ROW)
    return rows, room, #shows > rows + 1
end

local function draw_carousel(out, max)
    local rows, room, circle = menu_rows()
    local above, below, pitch, card = math.floor(rows / 2), math.ceil(rows / 2), room / rows, nil
    if circle then card = EDGE + above * pitch + CARD / 2
    else
        pitch = math.min(room / math.max(1, #shows - 1), ROW * 1.3)
        above, below = sel - 1 - slide, #shows - sel + slide
        card = EDGE + (room - (#shows - 1) * pitch) / 2 + above * pitch + CARD / 2
    end
    for i = math.ceil(-above - 1 - slide), math.floor(below + 1 - slide) do
        local far = i + slide      -- rows between this one and the card
        local x = shows[circle and (sel - 1 + i) % #shows + 1 or sel + i]
        if x and x ~= shows[sel] and math.abs(far) >= 0.5 then
            local y = card + far * pitch + clamp(far, -1, 1) * (CARD - pitch) / 2
            local name, px = fit(x.name, MEDIUM, 26, max)
            out[#out + 1] = text(name, LEFT, y, px, TEXT, 4, clamp(math.min(above + 1 + far, 1 - 3 * (far - below)), 0, 1))     -- quicker below, where the hint is
        end
    end
    return card - CARD / 2
end

local function draw_menu(out, hint)
    local column = list_width(shows, COLUMN)
    -- A light veil everywhere, one on the left, with a blurred right edge (the other edges stay off screen)
    out[#out + 1] = rect(0, 0, W, H, 0, INK, 0.2)
    out[#out + 1] = rect(-400, -400, 400 + column + 10, H + 800, 0, INK, 0.525):gsub("\\bord0", "\\bord0\\blur90", 1)
    out[#out + 1] = rect(-400, H - EDGE - STRIP, W + 800, 400, 0, INK, 0.7):gsub("\\bord0", "\\bord0\\blur20", 1)      -- and one under the hint
    if sub_t > 0 then return end        -- one list at a time
    local x = shows[sel]
    local i, t = shown(x)
    local m, label, title = memory(x), episode(x, i)
    local info = T.start:format(label) .. (pick and title and ", " .. title or "")
    if x.live then info = T.live elseif x.film then info = T.start_film end
    if t > 5 and m.dur then
        local min = math.max(1, math.ceil((m.dur - t) / 60))
        info = x.film and T.resume_film:format(min) or T.resume:format(label, min)
    end
    local room = column - 2 * (LEFT - EDGE)
    local y = draw_carousel(out, room)
    panel(out, EDGE, y, column, CARD)
    chosen(out, "name", x.name, y + (x.live and 50 or 42), LARGE, 36, room)
    chosen(out, "info", info, y + (x.live and 95 or 85), SMALL, 20, room)
    if not x.live then track(out, LEFT, y + 113, room, m.dur and t / m.dur or 0) end
    local count = T.of:format(sel, #shows)
    out[#out + 1] = text(count, W - LEFT, H - LEFT, SMALL, SOFT, 6)
    if hint then
        local px
        hint, px = fit(PC and T.hint_pc or T.hint_tv, SMALL, 16, W - 2 * LEFT - EDGE - width(count, SMALL))
        out[#out + 1] = text(hint, LEFT, H - LEFT, px, SOFT)
    end
end

-- The bottom of the screen: how far the episode is, and every message, one at a time. All return where they start.
local function draw_time(out, x)
    local y, right = H - EDGE - CARD, W - LEFT
    local label, title = episode(x, (current(x)))
    local t, dur = mp.get_property_number("time-pos", 0), mp.get_property_number("duration", 0)
    if x.film then label = "" end      -- the name is already on the left
    panel(out, EDGE, y, W - 2 * EDGE, CARD)
    local size      -- a file without a number has its whole name as label
    label, size = fit(label, MEDIUM, SMALL, W / 2 - LEFT)
    local name, px = fit(title or x.name, MEDIUM, SMALL, W - 2 * LEFT - EDGE - width(label, size))
    out[#out + 1] = text(name, LEFT, y + 36, px)
    out[#out + 1] = text(label, right, y + 36, size, TEXT, 6)
    track(out, LEFT, y + 68, W - 2 * LEFT, dur > 0 and t / dur or 0)
    out[#out + 1] = text(clock(t), LEFT, y + 101, SMALL)
    out[#out + 1] = text("-" .. clock(dur - t), right, y + 101, SMALL, TEXT, 6)
    if PC and mode == "pause" then
        local hint
        hint, size = fit(T.hint_pause, SMALL, 16, W - 2 * LEFT - 200)
        out[#out + 1] = text(hint, W / 2, y + 101, size, SOFT, 5)
    end
    return y
end

local function draw_message(out, s)
    local px
    s, px = fit(s, MEDIUM, SMALL, W - 2 * LEFT)
    panel(out, EDGE, H - EDGE - STRIP, width(s, px) + 2 * (LEFT - EDGE), STRIP)
    out[#out + 1] = text(s, LEFT, H - LEFT, px)
    return H - EDGE - STRIP
end

local function draw_volume(out)
    local mute, vol = mp.get_property_bool("mute"), math.floor(mp.get_property_number("volume", 0) + 0.5)
    local x = (W - COLUMN) / 2
    local left, right = x + LEFT - EDGE, x + COLUMN - (LEFT - EDGE)
    panel(out, x, H - EDGE - STRIP, COLUMN, STRIP)
    local name, px = fit(mute and T.muted or T.volume, MEDIUM, SMALL, 130)
    out[#out + 1] = text(name, left, H - LEFT, px)
    track(out, left + 146, H - LEFT, right - left - 146 - 70, mute and 0 or vol / 100)
    out[#out + 1] = text(tostring(vol), right, H - LEFT, MEDIUM, TEXT, 6)
    return H - EDGE - STRIP
end

local function draw_bottom(out)
    local x, left = playing(), math.ceil(MENU_BACK - idle_t)
    if vol_t > 0 then return draw_volume(out) end
    if mode == "menu" and #shows > 0 then
        if from_play and x and left <= MENU_WARN then return draw_message(out, T.back_in:format(left)) end
        if note then return draw_message(out, note) end
    elseif toast_t > 0 then return draw_message(out, toast)
    elseif asked_t or not x then return
    elseif mode == "pause" or seek_t > 0 then
        if x.live then return draw_message(out, x.name .. ", " .. T.live) end
        return draw_time(out, x)
    elseif mode == "play" and not ready and mp.get_time() - opened_t > 1 then return draw_message(out, T.connecting) end
end

-- Subtitles, audio or language: top left, down to where the bottom starts.
local function draw_side(out, bottom)
    local rows = math.min(#subs, math.floor((bottom - EDGE - STRIP - 8 - GAP) / ROW))
    local first = clamp(sub_at - math.floor(rows / 2), 1, #subs - rows + 1)
    local side = list_width(subs, SIDE)
    local room = side - 2 * (LEFT - EDGE)
    panel(out, EDGE, EDGE, side, STRIP + ROW * rows + 8)
    local title, px = fit(kind == "sub" and T.subtitles or T[kind], MEDIUM, SMALL, room)
    out[#out + 1] = text(title, LEFT, LEFT, px, SOFT)
    if kind == "sub" and #tracks("audio") > 1 then
        local hint, size = fit(PC and "A: " .. T.audio or T.press_audio, SMALL, 14, room - 12 - width(title, px))
        out[#out + 1] = text(hint, EDGE + side - (LEFT - EDGE), LEFT, size, SOFT, 6)
    end
    for r = 1, rows do
        local i, y = first + r - 1, EDGE + STRIP + ROW * (r - 0.5)
        if i == sub_at then out[#out + 1] = rect(EDGE + 8, y - ROW / 2, side - 16, ROW, 10, WHITE, 0.2) end
        if i == sub_at then chosen(out, "row", subs[i].name, y, MEDIUM, 26, room)
        else
            local name, size = fit(subs[i].name, MEDIUM, 26, room)
            out[#out + 1] = text(name, LEFT, y, size)
        end
    end
end

-- A page takes the whole screen: a title and a few lines, half way down.
local function draw_page(out, title, lines, progress)
    local px
    local y = (H - ROW - #lines * 36 - (progress and 40 or 0)) / 2
    out[#out + 1] = rect(0, 0, W, H, 0, INK, 1)
    title, px = fit(title, LARGE, MEDIUM, W - 2 * LEFT)
    out[#out + 1] = text(title, LEFT, y + ROW / 2, px)
    for i, l in ipairs(lines) do
        l, px = fit(l, SMALL + 4, 20, W - 2 * LEFT)
        out[#out + 1] = text(l, LEFT, y + ROW + (i - 0.5) * 36, px, SOFT)
    end
    if progress then track(out, LEFT, y + ROW + #lines * 36 + 25, W - 2 * LEFT, progress) end
end

-- The keys: a table that fills the page.
local function draw_help(out)
    local keys = PC and { T.key_space, T.key_enter, "← →", "↑ ↓", T.key_page, "S  A", "L", "M", "F", "Esc", "Z", "T" }
        or { "↑ ↓", T.key_enter, "← →", "M", "T", "Esc" }
    local pitch = math.min(48, (H - 2 * EDGE) / (#keys + 2))
    local px = pitch > 42 and W > 1200 and MEDIUM or SMALL
    local top, right = (H - pitch * (#keys + 2)) / 2, W - LEFT
    -- Two texts: during the episode, in the menu. A single one can be as wide as both.
    local second, third = LEFT + (W - 2 * LEFT) * 0.2, LEFT + (W - 2 * LEFT) * 0.69
    local function line(n, key, a, b, color)
        local y = top + pitch * (n + 0.5)
        local function cell(s, x, stop)
            local size
            s, size = fit(s, px, 15, stop - x)
            out[#out + 1] = text(s, x, y, size, color)
        end
        cell(key, LEFT, second - 12)
        if a then cell(a, second, b and third - 12 or right) end
        if b then cell(b, third, right) end
    end
    out[#out + 1] = rect(0, 0, W, H, 0, INK, 1)
    line(0, T.keys, PC and T.help_play, PC and T.help_menu, SOFT)
    for i, k in ipairs(keys) do
        if PC then line(i, k, T.help_pc[i][1], T.help_pc[i][2]) else line(i, k, T.help[i]) end
    end
    local close, size = fit(T.help_close, px, 15, right - LEFT)
    out[#out + 1] = text(close, LEFT, top + pitch * (#keys + 1.5), size, SOFT)
end

local glide      -- redraws at every frame while something moves
local function draw()
    scrolling = false
    local out, held, bottom = {}, series_down and mp.get_time() - series_down or 0, nil
    -- With no video open, mpv leaves the remains of the previous one on screen
    if not mp.get_property_native("video-params") then out[1] = rect(0, 0, W, H, 0, BLACK, 1) end
    if mode == "off" then draw_page(out, T.off, PC and T.off_pc or T.off_tv, 1)
    elseif held > HOLD then draw_page(out, T.hold, T.hold_text, (held - HOLD) / (HOLD_OFF - HOLD))
    elseif help then draw_help(out)
    else
        if mode == "menu" and #shows == 0 then
            if sub_t > 0 then draw_page(out, "", {})        -- one list at a time
            else draw_page(out, T.empty, PC and { T.empty_pc, ROOT, T.empty_end } or { T.empty_tv[1], T.empty_tv[2], T.empty_end }) end
        elseif asked_t then
            local left = math.ceil(math.max(touched, asked_t) + ASK_OFF - mp.get_time())
            draw_page(out, T.ask, { PC and T.ask_pc or T.ask_tv, T.ask_off:format(math.max(0, left)) })
        end
        local over = {}
        bottom = draw_bottom(over)
        if mode == "menu" and #shows > 0 then draw_menu(out, not bottom) end
        for _, s in ipairs(over) do out[#out + 1] = s end
        if sub_t > 0 then draw_side(out, bottom or H) end
    end
    local live = (mode == "play" or mode == "pause") and held <= HOLD and not asked_t and not help
    mp.set_property_bool("sub-visibility", live)
    mp.set_property_number("sub-pos", bottom and math.floor(100 * bottom / H + 1) or 100)   -- above what is at the bottom
    local data = table.concat(out, "\n")
    if data ~= osd.data then osd.data = data osd:update() end
    if scrolling then glide:resume() end
end

-- Controls --------------------------------------------------------------------------------------------

glide = mp.add_periodic_timer(1 / 60, function()
    slide = slide * 0.72
    if math.abs(slide) < 0.02 then slide = 0 end
    if slide == 0 and not scrolling then glide:kill() end
    draw()
end, true)

local function turn(d)
    if mode == "off" then return end
    sub_t = 0
    if mode ~= "menu" then open_menu()
    elseif #shows > 1 then
        local n, i = #shows, sel + d
        i = n >= 5 and (i - 1) % n + 1 or math.max(1, math.min(n, i))
        if i ~= sel then
            local _, _, circle = menu_rows()
            slide = slide + (circle and d or i - sel) glide:resume()
            preview:kill() preview:resume()
            pick = nil
        end
        sel, note = i, nil
    end
    idle_t = 0
    draw()
end

-- In the menu the volume knob chooses the episode, which only changes when confirmed.
local function choose(x, d)
    local i = math.max(1, math.min(#x.eps, shown(x) + d))
    pick, note, idle_t = x.eps[i], nil, 0
    preview:kill() preview:resume()
end

local function press()
    if sub_t > 0 then sub_t = 0
    elseif mode == "menu" then
        local x = shows[sel]
        if not x then return end
        local m, e = memory(x), x.eps[(shown(x))]
        if pick and e ~= m.file then m.file, m.t, m.dur = e, 0, nil end
        play(x)
    elseif mode == "play" then
        mode, paused_t = "pause", mp.get_time()
        mp.set_property_bool("pause", true)
        store()
    elseif mode == "pause" then
        local x = playing()
        if x then play(x) else open_menu() end
    end
    draw()
end

local function volume(d)
    if mode == "off" then return end
    if sub_t > 0 then
        if d ~= 0 then turn_subs(d)
        elseif kind == "sub" and #tracks("audio") > 1 then open_tracks("audio")
        else sub_t = 0 save_state() end
    elseif d ~= 0 and mode == "menu" and shows[sel] and not shows[sel].live then choose(shows[sel], d)
    else
        if d == 0 then mp.commandv("cycle", "mute")
        else
            mp.set_property_bool("mute", false)
            mp.set_property_number("volume", math.max(0, math.min(100, mp.get_property_number("volume", 50) + d * 5)))
        end
        vol_t = 2
    end
    draw()
end

local function quit() store() mp.command("quit") end
mp.add_forced_key_binding("CLOSE_WIN", "close", quit)

local function turn_off()
    store()
    series_down, mode, off_t = nil, "off", 0
end

local function touch() touched, alone, help, idle_t = mp.get_time(), 0, nil, 0 end

-- H stops the episode while the keys are shown; H again or Esc goes back to it, any other key does
-- its own job in a paused episode: Space and Enter carry on.
local function show_help()
    local was = help
    touch()
    if mode == "off" then return end
    if not was then
        was = mode
        if mode == "play" then sub_t = 0 press() end
        help = was
    elseif was == "play" and mode == "pause" then press() end
    draw()
end
for _, k in ipairs { "h", "H" } do mp.add_forced_key_binding(k, "help-" .. k, show_help) end

local function bind(k, name, fn, once)
    mp.add_forced_key_binding(k, name, function()
        if help and k == "ESC" then return show_help() end
        touch()
        fn()
    end, { repeatable = not once })
end

-- The TV: the keys stand for the two knobs.
local function bind_knobs()
    bind("UP", "series-up", function() turn(-1) end)
    bind("DOWN", "series-down", function() turn(1) end)
    bind("LEFT", "volume-down", function() volume(-1) end)
    bind("RIGHT", "volume-up", function() volume(1) end)

    mp.add_forced_key_binding("ENTER", "series-press", function(e)
        touch()
        if mode == "off" then return end
        if e.event == "press" then press()
        elseif e.event == "down" then series_down, was_paused = mp.get_time(), mp.get_property_bool("pause")
        elseif e.event == "up" and series_down then
            local held = mp.get_time() - series_down
            series_down = nil
            if held <= HOLD then press() else
                idle_t = 0
                mp.set_property_bool("pause", was_paused)
                draw()
            end
        end
    end, { complex = true })

    for _, k in ipairs { "m", "M" } do mp.add_forced_key_binding(k, "volume-press-" .. k, function(e)
        touch()
        if e.event == "press" then volume(0)
        elseif e.event == "down" then vol_down, vol_long = mp.get_time(), false
        elseif e.event == "up" and vol_down then
            vol_down = nil
            if not vol_long then volume(0) end
        end
    end, { complex = true }) end
    bind("ESC", "quit", quit, true)
end

-- The PC: the keys of the usual video players.
local function up_down(d)
    if sub_t <= 0 and mode == "menu" then turn(d)
    else volume(sub_t > 0 and d or -d) end      -- with a panel open, volume() scrolls it
end

local function left_right(d)
    sub_t = 0
    local x = shows[sel]
    if mode ~= "menu" then seek(d * 10)
    elseif x and not x.live then choose(x, d) end
end

local function toggle_tracks(what)
    if sub_t > 0 and kind == what then sub_t = 0 save_state() return end
    if mode == "off" or asked_t or (mode == "menu") ~= (what == "language") then return end
    if what == "audio" and #tracks(what) < 2 then toast, toast_t, sub_t, vol_t = T.no_audio, 2, 0, 0
    else open_tracks(what) end
end

-- Not on the knobs: on the TV it is set once, with a keyboard plugged in.
local function change_ask()
    if mode == "off" then return end
    saved.ask = (ask_after() + 1) % 4
    local x = mode == "menu" and shows[sel] or playing()
    local one, more = T.after_one, T.after
    if x and x.live then one, more = T.after_hour, T.after_hours end
    local s = T.auto:format(saved.ask == 0 and T.never or saved.ask == 1 and one or more:format(saved.ask))
    if saved.ask == 0 then asked_t = nil end     -- an ordinary pause is left
    if mode == "menu" and #shows > 0 then note = s else toast, toast_t, sub_t, vol_t = s, 2, 0, 0 end
    save_state()
end
for _, k in ipairs { "t", "T" } do bind(k, "ask-" .. k, change_ask, true) end

if PC then
    bind("UP", "up", function() up_down(-1) end)
    bind("DOWN", "down", function() up_down(1) end)
    bind("LEFT", "left", function() left_right(-1) end)
    bind("RIGHT", "right", function() left_right(1) end)
    for _, k in ipairs { "SPACE", "ENTER", "KP_ENTER" } do
        bind(k, "menu-" .. k, function()
            if sub_t <= 0 and mode == "play" then turn(0) else press() end     -- turn() opens the menu
        end, true)
    end
    for _, k in ipairs { "m", "M" } do bind(k, "mute-" .. k, function() sub_t = 0 volume(0) end, true) end
    for k, what in pairs { s = "sub", a = "audio", l = "language" } do
        for _, c in ipairs { k, k:upper() } do bind(c, what .. "-" .. c, function() toggle_tracks(what) end, true) end
    end
    for _, k in ipairs { "f", "F", "F11", "MBTN_LEFT_DBL" } do bind(k, "full-screen-" .. k, full_screen, true) end
    mp.observe_property("display-names", "native", follow_monitor)
    mp.observe_property("fullscreen", "bool", follow_monitor)
    for _, k in ipairs { "z", "Z" } do bind(k, "picture-" .. k, change_scale, true) end
    bind("ESC", "quit", function()
        if sub_t > 0 then sub_t = 0 save_state() return end
        -- The monitor is still remembered: only F forgets it
        if mp.get_property_bool("fullscreen") then mp.set_property_bool("fullscreen", false) else quit() end
    end, true)
    bind("PGUP", "episode-previous", function() skip(-1) end, true)
    bind("PGDWN", "episode-next", function() skip(1) end, true)
else
    bind_knobs()
end

local before, saved_at, scanned_at = mp.get_time(), 0, 0
mp.add_periodic_timer(0.05, function()
    local now = mp.get_time()
    local dt = now - before
    before = now
    vol_t, toast_t, sub_t, seek_t = vol_t - dt, toast_t - dt, sub_t - dt, seek_t - dt
    if vol_down and not vol_long and now - vol_down > 0.5 then
        vol_long = true
        if mode ~= "off" and not asked_t then open_tracks(mode == "menu" and "language" or "sub") end
    end
    if series_down and now - series_down > HOLD then
        remember()
        mp.set_property_bool("pause", true)
        if now - series_down >= HOLD_OFF then turn_off() end
    end
    if asked_t and mode == "pause" and now - math.max(touched, asked_t) >= ASK_OFF then turn_off() end
    check_stall(now)
    if mode == "play" then
        remember()
        if now - saved_at > 10 then saved_at = now save_state() end
        local x = playing()
        if x and x.live and ask_after() > 0 and now - touched >= ask_after() * HOUR then
            store()
            ask()
        end
        if x and not x.live and ready and bar_n < math.huge and now > bar_t and memory(x).scale ~= "original" then
            check_bars(x)
        end
    elseif mode == "menu" and not series_down then
        if now > scanned_at then
            local first = #shows == 0
            scan()
            -- shortcut: reads everything again each time; a huge folder is read less often
            scanned_at = mp.get_time() + math.max(5, 50 * (mp.get_time() - now))
            if first and #shows > 0 then preview:resume() end
        end
        if from_play and not help then
            idle_t = idle_t + dt
            local x = playing()
            if idle_t >= MENU_BACK and x then play(x) end
        end
    elseif mode == "off" then
        off_t = off_t + dt
        if off_t > 2.5 then mp.command("quit") end
    end
    draw()
end)
mp.observe_property("osd-dimensions", "native", resize)
mp.observe_property("display-hidpi-scale", "number", resize)
mp.register_event("shutdown", function() remember() save_state() end)

load_state()
for _, l in ipairs(LANGUAGES) do if l.code == saved.language then T = l end end
mp.set_property_number("volume", tonumber(saved.volume) or 50)
resize()
scan()
-- Up to version 0.4.0 the videos in the main folder were a single series, even the films
local root = ROOT:match("([^/]+)$") or ROOT
local old = saved.series[root]
for _, x in ipairs(shows) do
    if x.film and type(old) == "table" and old.file == x.id and not saved.series[x.id] then
        saved.series[x.id], saved.series[root] = old, nil
        if saved.last == root then saved.last = x.id end
    end
end
sel = index_of(saved.last) or 1
if #shows > 0 then preview:resume() end
draw()
