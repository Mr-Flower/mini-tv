-- Mini TV: menu delle serie, ripresa, volume e sottotitoli, disegnati sopra mpv.
-- Le misure sono in pixel di uno schermo 800x480 e si adattano a ogni finestra.
local mp = require "mp"
local msg = require "mp.msg"
local utils = require "mp.utils"
local assdraw = require "mp.assdraw"

local ROOT = os.getenv("MINITV_SERIE") or ""
local PC = os.getenv("MINITV_PC")       -- versione per PC: scelta della cartella, avanti e indietro
local STATE = os.getenv("MINITV_STATO") or "stato.json"

local VIDEO = {}
for e in ("mkv mp4 avi m4v mov webm ts m2ts mpg mpeg wmv flv ogm"):gmatch("%S+") do VIDEO[e] = true end
local LANG = {
    it = "Italiano", ita = "Italiano", en = "Inglese", eng = "Inglese", ja = "Giapponese", jpn = "Giapponese",
    fr = "Francese", fre = "Francese", fra = "Francese", de = "Tedesco", ger = "Tedesco", deu = "Tedesco",
    es = "Spagnolo", spa = "Spagnolo", pt = "Portoghese", por = "Portoghese",
}
local NONE = "Nessuno"

local MENU_BACK, MENU_WARN = 15, 5      -- secondi senza tocchi prima di tornare all'episodio
local HOLD, HOLD_OFF = 0.4, 2           -- pressione lunga, e durata che spegne

local shows = {}                        -- { name =, dir =, eps = { percorsi relativi o link }, titles = { [link] = titolo }, live = }
local saved = { serie = {} }            -- posizione, durata e sottotitoli di ogni serie
local mode = "menu"                     -- home (solo PC), menu, play, pause, off
local at, sel = nil, 1                  -- serie in riproduzione (nome) e riga scelta nel menu
local from_play = false                 -- il menu è stato aperto durante un episodio
local loaded, ready = nil, false        -- file caricato, e se la sua posizione è affidabile
local note, toast = nil, nil
local vol_t, toast_t, sub_t, idle_t, off_t, seek_t = 0, 0, 0, 0, 0, 0
local home, home_at, asking = {}, 1, false  -- cartelle recenti, solo su PC
local subs, sub_at = {}, 1
local serie_down, vol_down, vol_long    -- istante di pressione delle due manopole
local slide = 0
local opened_t, paused_t = 0, 0            -- quando è stato aperto il file, e quando è iniziata la pausa

-- Nomi ------------------------------------------------------------------------------------------

-- Ordine naturale: l'episodio 2 viene prima del 10.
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
    end
end

-- Dal percorso di un file ricava l'etichetta ("S01E05") e, se c'è, il titolo.
local function describe(path)
    local folder, name = path:match("^(.-)([^/]+)$")
    name = name:gsub("%.%w+$", ""):gsub("%b[]", " ")
    if not name:find(" ") then name = name:gsub("[._]", " ") end
    local _, stop, s, e = last(name, "[Ss](%d+)%s*[Ee](%d+)")
    if not stop then _, stop, s, e = last(" " .. name .. " ", "%D(%d%d?)x(%d%d%d?)%D") if stop then stop = stop - 2 end end
    if not stop then
        for _, p in ipairs { "[Ee]pisodio%s*(%d+)", "[Ee]pisode%s*(%d+)", "%f[%a][Ee]p?%.?%s*(%d+)", "%-%s*(%d+)%f[%D]", "^%s*(%d+)%f[%D]", "%s(%d+)%s*$" } do
            _, stop, e = last(name, p)
            if stop then break end
        end
        s = folder:match("[Ss]tagione%s*(%d+)") or folder:match("[Ss]eason%s*(%d+)")
    end
    if not stop then return name end
    local title = name:sub(stop + 1)
    for _, junk in ipairs { "%(?%d%d%d%d?p", "[Bb][Ll][Uu]%-?[Rr]ay", "%f[%a]WEB", "%f[%a][xXhH]%.?26[45]", "%f[%a]BD[Rr]ip", "%f[%a]DVD" } do
        local i = title:find(junk)
        if i then title = title:sub(1, i - 1) end
    end
    title = title:gsub("^[%s%-_:.]+", ""):gsub("[%s%-_:.]+$", "")
    local label = s and ("S%02dE%02d"):format(tonumber(s), tonumber(e)) or ("Episodio %d"):format(tonumber(e))
    return label, title ~= "" and title or nil
end

local function is_link(s) return s:find("^%a[%w+.-]*://") ~= nil end

-- Etichetta e titolo dell'episodio i di una serie.
local function episode(x, i)
    local e = x.eps[i]
    if x.live then return "In diretta" end
    if not is_link(e) then return describe(e) end
    if x.titles[e] then
        local label, title = describe(x.titles[e] .. ".m3u")
        if label ~= x.titles[e] then return label, title end
        return "Episodio " .. i, label
    end
    local file = e:gsub("[?#].*$", ""):match("[^/]*$"):gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    local label, title = describe(file)
    if label:find("^S%d+E%d+$") then return label, title end
    return "Episodio " .. i     -- nomi come 64433.mkv non dicono niente
end

-- Stato su disco ----------------------------------------------------------------------------------

local function load_state()
    local f = io.open(STATE, "r")
    if not f then return end
    local data = utils.parse_json(f:read("*a") or "")
    f:close()
    if type(data) == "table" and type(data.serie) == "table" then saved = data
    else msg.warn("Stato illeggibile, riparto da zero: " .. STATE) end
end

-- Scrive a parte e poi rinomina: se manca la corrente resta valido il file di prima.
local function save_state()
    saved.volume = mp.get_property_number("volume")
    local f, err = io.open(STATE .. ".nuovo", "w")
    if f then
        local ok = f:write(utils.format_json(saved))
        ok = f:close() and ok
        if ok then ok, err = os.rename(STATE .. ".nuovo", STATE) end
        if ok then return end
    end
    msg.error("Posizione non salvata: " .. tostring(err))
end

-- Serie -------------------------------------------------------------------------------------------

local function collect(dir, rel, eps, lists, depth)
    for _, f in ipairs(utils.readdir(dir, "files") or {}) do
        local ext = (f:match("%.(%w+)$") or ""):lower()
        if f:find("^%.") then -- file nascosti e copie in corso
        elseif VIDEO[ext] then eps[#eps + 1] = rel .. f
        elseif ext == "m3u" or ext == "m3u8" then lists[#lists + 1] = rel .. f end
    end
    if depth == 0 then return end
    for _, d in ipairs(utils.readdir(dir, "dirs") or {}) do
        if not d:find("^%.") then collect(dir .. "/" .. d, rel .. d .. "/", eps, lists, depth - 1) end
    end
end

-- Legge i link di un file .m3u: { url =, title = }. Un link a un file video è un episodio, ogni altro è un canale.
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
                local ext = line:gsub("[?#].*$", ""):match("%.(%w+)$") or ""
                local to = VIDEO[ext:lower()] and eps or live
                to[#to + 1] = { url = line, title = title }
            end
            title = nil
        end
    end
    f:close()
end

local function index_of(name)
    for i, x in ipairs(shows) do if x.name == name then return i end end
end

-- Aggiunge al menu una serie (video e link a episodi) e i canali trovati nella stessa cartella.
local function add(name, dir, eps, lists)
    table.sort(eps, natural)
    table.sort(lists, natural)
    local links, live, titles = {}, {}, {}
    for _, f in ipairs(lists) do read_list(dir .. "/" .. f, links, live) end
    for _, e in ipairs(links) do eps[#eps + 1], titles[e.url] = e.url, e.title end
    local function put(x)
        local n, base = 1, x.name
        while index_of(x.name) do n = n + 1 x.name = base .. " " .. n end
        shows[#shows + 1] = x
    end
    if #eps > 0 then put { name = name, dir = dir, eps = eps, titles = titles } end
    for _, c in ipairs(live) do
        put { name = #live == 1 and #eps == 0 and name or c.title or name, dir = dir, eps = { c.url }, live = true }
    end
end

local function scan()
    local chosen = shows[sel] and shows[sel].name
    shows = {}
    -- Direttamente nella cartella scelta: i video formano una serie sola, ogni .m3u è una voce a sé.
    local loose, lists = {}, {}
    collect(ROOT, "", loose, lists, 0)
    if #loose > 0 then add(ROOT:match("([^/]+)$") or ROOT, ROOT, loose, {}) end
    for _, f in ipairs(lists) do add(f:gsub("%.%w+$", ""), ROOT, {}, { f }) end
    for _, d in ipairs(utils.readdir(ROOT, "dirs") or {}) do
        if not d:find("^%.") then
            local eps, more = {}, {}
            collect(ROOT .. "/" .. d, "", eps, more, 2)
            add(d, ROOT .. "/" .. d, eps, more)
        end
    end
    table.sort(shows, function(a, b) return natural(a.name, b.name) end)
    sel = index_of(chosen) or math.max(1, math.min(sel, #shows))
end

local function memory(x)
    local m = saved.serie[x.name]
    if not m then m = { t = 0 } saved.serie[x.name] = m end
    return m
end

-- Episodio a cui è arrivata la serie; se il file non c'è più, il primo che viene dopo.
local function current(x)
    local m = memory(x)
    if m.file then
        local k = key(m.file)
        for i, f in ipairs(x.eps) do
            if f == m.file then return i, m.t or 0 end
            if key(f) > k and not is_link(f) and not is_link(m.file) then return i, 0 end
        end
    end
    return 1, 0
end

local function playing() return at and shows[index_of(at) or 0] end

-- Riproduzione --------------------------------------------------------------------------------------

local function open(x, paused)
    local i, t = current(x)
    local path = is_link(x.eps[i]) and x.eps[i] or x.dir .. "/" .. x.eps[i]
    if path ~= loaded then
        loaded, ready, opened_t = path, false, mp.get_time()
        mp.set_property("start", t > 0 and tostring(t) or "none")   -- una diretta parte da adesso, non da zero
        mp.set_property("sid", "auto")
        mp.commandv("loadfile", path)
    end
    mp.set_property_bool("pause", paused)
end

local preview = mp.add_timeout(0.25, function()
    local x = shows[sel]
    if mode ~= "menu" or not x then return end
    local e = x.eps[(current(x))]
    if not is_link(e) then return open(x, true) end
    -- Un link è lento ad aprirsi: niente anteprima, a meno che sia quello già aperto.
    if e ~= loaded then
        loaded, ready = nil, false
        mp.commandv("stop")
    end
end, true)

local function remember()
    local x = playing()
    if not x or x.live or not ready or (mode ~= "play" and mode ~= "pause") then return end
    local m, t = memory(x), mp.get_property_number("time-pos")
    if t then m.file, m.t, m.dur = x.eps[(current(x))], t, mp.get_property_number("duration") end
end

local function open_menu()
    remember()
    save_state()
    from_play, note, sub_t, idle_t = mode == "play", nil, 0, 0
    mode = "menu"
    local x = playing()
    if not (x and x.live) then mp.set_property_bool("pause", true) end   -- una diretta va avanti dietro il menu
    scan()
    sel = index_of(at) or sel
    preview:kill() preview:resume()
end

local function play(x)
    at, saved.ultima, mode, note = x.name, x.name, "play", nil
    preview:kill()
    local m = memory(x)
    local i, t = current(x)
    m.file, m.t = x.eps[i], t
    open(x, false)
end

-- Passa all'episodio dopo; a fine serie riparte dal primo e torna al menu.
local function advance(broken)
    local x = playing()
    loaded, ready = nil, false
    if not x then return open_menu() end
    local m, i = memory(x), (current(x))
    if x.live or broken and is_link(x.eps[i]) then
        open_menu()
        from_play = false
        note = broken and "Non riesco ad aprirlo: controlla link e rete" or "La trasmissione si è interrotta"
        return
    end
    local label = episode(x, i)
    m.file, m.t, m.dur = x.eps[i + 1] or x.eps[1], 0, nil
    if broken or i == #x.eps then
        open_menu()
        from_play = false
        note = broken and label .. " non si legge, l'ho saltato" or "Serie finita, ricomincia da capo"
    else
        play(x)
        local next_label, title = episode(x, i + 1)
        toast, toast_t = next_label .. ", " .. (title or x.name), 4
    end
    save_state()
end

mp.register_event("playback-restart", function() ready = loaded ~= nil and mp.get_property("path") == loaded end)
mp.register_event("end-file", function(e)
    if e.reason ~= "eof" and e.reason ~= "error" then return end
    if mode == "play" then advance(e.reason == "error") else loaded, ready = nil, false end
end)

-- Versione PC: cartelle e spostamenti ----------------------------------------------------------------

local PICK = "Scegli una cartella"

local function open_home()
    remember()
    home, home_at, sub_t, note = {}, 1, 0, nil
    for _, d in ipairs(saved.cartelle or {}) do
        local i = utils.file_info(d)
        if i and i.is_dir then home[#home + 1] = { name = d:match("([^/]+)$") or d, dir = d } end
    end
    home[#home + 1] = { name = PICK }
    mode, from_play = "home", false
    preview:kill()
    loaded, ready = nil, false
    mp.commandv("stop")
end

local function open_folder(dir)
    ROOT, shows, at, sel, idle_t = dir, {}, nil, 1, 0
    scan()
    mode, from_play, note = "menu", false, nil
    if #shows == 0 then return end
    local recent = { dir }
    for _, d in ipairs(saved.cartelle or {}) do if d ~= dir and #recent < 5 then recent[#recent + 1] = d end end
    saved.cartelle = recent
    sel = index_of(saved.ultima) or 1
    preview:resume()
    save_state()
end

-- Finestra di scelta del sistema: kdialog su KDE, altrimenti zenity.
local function pick_folder(second)
    local start = saved.cartelle and saved.cartelle[1] or os.getenv("HOME") or "/"
    local kde = (os.getenv("XDG_CURRENT_DESKTOP") or ""):find("KDE") ~= nil
    if second then kde = not kde end
    local args = kde and { "kdialog", "--title", "Mini TV", "--getexistingdirectory", start }
        or { "zenity", "--file-selection", "--directory", "--title=Mini TV", "--filename=" .. start .. "/" }
    asking = true
    mp.command_native_async({ name = "subprocess", args = args, playback_only = false, capture_stdout = true, capture_stderr = true }, function(_, r)
        asking = false
        if not r or r.error_string == "init" then
            if second then note = "Installa kdialog o zenity per scegliere la cartella" else pick_folder(true) end
        elseif r.status == 0 then
            local dir = r.stdout:gsub("\n$", "")
            if dir ~= "/" then dir = dir:gsub("/$", "") end
            if dir ~= "" and mode == "home" then open_folder(dir) end
        end
    end)
end

local function seek(secs)
    local x = playing()
    if mode ~= "play" and mode ~= "pause" or x and x.live then return end
    mp.commandv("seek", secs, "relative+exact")
    seek_t = 2
end

-- Lo schermo intero riguarda il monitor dove si trova la finestra, e viene ricordato per la volta dopo.
local function full_screen()
    local on = not mp.get_property_bool("fullscreen")
    if on then mp.set_property("fs-screen-name", "") end
    mp.set_property_bool("fullscreen", on)
    saved.monitor = on and (mp.get_property_native("display-names") or {})[1] or nil
    save_state()
end

local function skip(d)
    local x = mode ~= "menu" and playing()
    if not x then return end
    local i = current(x) + d
    if i > #x.eps or x.live then return end
    local m = memory(x)
    m.file, m.t, m.dur = x.eps[math.max(1, i)], 0, nil
    loaded, seek_t = nil, 0
    play(x)
    local label, title = episode(x, math.max(1, i))
    toast, toast_t = label .. ", " .. (title or x.name), 4
end

-- Sottotitoli -----------------------------------------------------------------------------------------

local function sub_tracks()
    local list, seen = { { name = NONE, id = "no" } }, {}
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "sub" then
            local name = t.title or LANG[t.lang or ""] or t.lang or "Traccia"
            seen[name] = (seen[name] or 0) + 1
            if seen[name] > 1 then name = name .. " " .. seen[name] end
            list[#list + 1] = { name = name, id = t.id, on = t.selected }
        end
    end
    return list
end

-- La scelta fatta per una serie vale per tutti i suoi episodi; altrimenti decide il file.
mp.register_event("file-loaded", function()
    local x = mode == "menu" and shows[sel] or playing()
    local want = x and memory(x).sub
    if not want then return end
    for _, s in ipairs(sub_tracks()) do if s.name == want then mp.set_property("sid", s.id) end end
end)

local function open_subs()
    subs, sub_at = sub_tracks(), 1
    for i, s in ipairs(subs) do if s.on then sub_at = i end end
    sub_t, vol_t, toast_t = 6, 0, 0
end

local function turn_subs(d)
    sub_at = (sub_at - 1 + d) % #subs + 1
    sub_t = 6
    mp.set_property("sid", subs[sub_at].id)
    local x = playing()
    if x then memory(x).sub = subs[sub_at].name end
end

-- Disegno -----------------------------------------------------------------------------------------------

local W, H = 800, 480
local OX, OY = 0, 0     -- spazio in più ai lati o sopra e sotto, se lo schermo non è 800x480
local TEXT, SOFT, INK, BLACK, WHITE = "F5F7F4", "C6C7B9", "17150D", "000000", "FFFFFF"   -- BGR
local FONT = { [false] = "Rounded Mplus 1c Medium", [true] = "Rounded Mplus 1c ExtraBold" }
local LINE = 1.395      -- altezza della riga di questo font rispetto al corpo
local osd = mp.create_osd_overlay("ass-events")
local ruler = mp.create_osd_overlay("ass-events")
ruler.hidden, ruler.compute_bounds = true, true

local function alpha(a) return ("%02X"):format(math.floor((1 - a) * 255 + 0.5)) end

local function rect(x, y, w, h, r, color, a)
    local d = assdraw.ass_new()
    d:draw_start()
    if r > 0 then d:round_rect_cw(x, y, x + w, y + h, r) else d:rect_cw(x, y, x + w, y + h) end
    d:draw_stop()
    return ("{\\an7\\pos(%.1f,%.1f)\\bord0\\shad0\\1c&H%s&\\1a&H%s&}"):format(OX, OY, color, alpha(a)) .. d.text
end

local function style(px, bold) return ("\\bord0\\shad0\\b0\\q2\\fn%s\\fs%.1f"):format(FONT[bold], px * LINE) end
local function escape(s) return (s:gsub("\\", "\\\226\129\160"):gsub("{", "\\{"):gsub("%c", " ")) end

-- y è il centro della riga; an: 4 a sinistra, 6 a destra.
local function text(s, x, y, px, bold, color, an)
    return ("{\\an%d\\pos(%.1f,%.1f)%s\\1c&H%s&\\1a&H00&}"):format(an or 4, x + OX, y + OY, style(px, bold), color or TEXT) .. escape(s)
end

local widths = {}
local function width(s, px, bold)
    local k = px .. tostring(bold) .. s
    if not widths[k] then
        ruler.data = ("{\\an7\\pos(0,0)%s}"):format(style(px, bold)) .. escape(s)
        local b = ruler:update()
        if not b or not b.x1 then return 0 end
        widths[k] = b.x1
    end
    return widths[k]
end

-- Rimpicciolisce il testo finché ci sta, poi lo tronca.
local function fit(s, px, min, max, bold)
    while px > min and width(s, px, bold) > max do px = px - 2 end
    if width(s, px, bold) <= max then return s, px end
    while #s > 0 and width(s .. "…", px, bold) > max do s = s:gsub("[%z\1-\127\194-\244][\128-\191]*$", "") end
    return s .. "…", px
end

local function track(out, x, y, w, h, p)
    out[#out + 1] = rect(x, y, w, h, h / 2, WHITE, 0.28)
    p = math.max(0, math.min(1, p))
    if p > 0 then out[#out + 1] = rect(x, y, math.max(h, w * p), h, h / 2, TEXT, 1) end
end
local function panel(out, x, y, w, h) out[#out + 1] = rect(x, y, w, h, 14, INK, 0.9) end
local function clock(s) s = math.max(0, math.floor(s)) return ("%02d:%02d"):format(math.floor(s / 60), s % 60) end

-- Velo scuro sul fotogramma, più leggero verso destra.
local VEIL = {}
local function resize()
    local d = mp.get_property_native("osd-dimensions")
    local shape = d and d.h and d.h > 0 and d.w / d.h or W / H
    local w, h = math.max(W, H * shape), math.max(H, W / shape)
    OX, OY, widths = (w - W) / 2, (h - H) / 2, {}
    osd.res_x, osd.res_y, ruler.res_x, ruler.res_y = w, h, w, h
    -- Un velo leggero ovunque più uno a sinistra, col bordo destro sfocato (gli altri restano fuori schermo).
    VEIL = {
        rect(-OX, -OY, w, h, 0, INK, 0.2),
        (rect(-OX - 400, -OY - 400, OX + 1010, h + 800, 0, INK, 0.525):gsub("\\bord0", "\\bord0\\blur90", 1)),
    }
end

local function draw_list(out, list, chosen, info, progress, hint)
    local n = #list
    for _, row in ipairs { { -2, 48 }, { -1, 110 }, { 1, 318 }, { 2, 380 } } do
        local i = chosen + row[1]
        if n >= 5 then i = (i - 1) % n + 1 end
        if list[i] then out[#out + 1] = text(fit(list[i].name, 30, 30, 500, false), 56, row[2] + slide, 30, false) end
    end
    out[#out + 1] = rect(24, 146, 600, 136, 14, BLACK, 0.62)
    local name, px = fit(list[chosen].name, 44, 30, 536, true)
    out[#out + 1] = text(name, 56, 189, px, true)
    info, px = fit(info, 23, 18, 536, false)
    out[#out + 1] = text(info, 56, 234, px, false)
    if progress then track(out, 56, 257, 536, 8, progress) end
    out[#out + 1] = text(hint, 56, 444, 21, false)
    out[#out + 1] = text(chosen .. " di " .. n, 760, 444, 21, true, TEXT, 6)
end

local function draw_menu(out)
    for _, v in ipairs(VEIL) do out[#out + 1] = v end
    local x = shows[sel]
    local i, t = current(x)
    local m, label = memory(x), episode(x, i)
    local info = "Inizia da " .. label
    if x.live then info = "In diretta" end
    if t > 5 and m.dur then info = ("Riprendi %s, mancano %d min"):format(label, math.max(1, math.ceil((m.dur - t) / 60))) end
    local left = math.ceil(MENU_BACK - idle_t)
    draw_list(out, shows, sel, note or info, not x.live and (m.dur and t / m.dur or 0) or nil,
        from_play and left <= MENU_WARN and "Torno all'episodio tra " .. left
        or PC and "Invio per avviare, O per cambiare cartella" or "Gira per scorrere, premi per avviare")
end

local function draw_home(out)
    out[#out + 1] = rect(-OX, -OY, W + 2 * OX, H + 2 * OY, 0, INK, 1)
    local h = home[home_at]
    draw_list(out, home, home_at, asking and "Scegli nella finestra che si è aperta" or note or h.dir or "Quella che contiene le tue serie", nil,
        "Invio per aprire, F per lo schermo intero")
end

local function draw_pause(out)
    local x = playing()
    if not x then return end
    local label, title = episode(x, (current(x)))
    local t, dur = mp.get_property_number("time-pos", 0), mp.get_property_number("duration", 0)
    if x.live then
        panel(out, 24, 380, 752, 76)
        out[#out + 1] = text(fit(x.name, 30, 24, 480, true), 52, 418, 30, true)
        out[#out + 1] = text(label, 748, 418, 30, false, TEXT, 6)
        return
    end
    panel(out, 24, 318, 752, 138)
    local name, px = fit(title or x.name, 30, 24, 660 - width(label, 30, false), true)
    out[#out + 1] = text(name, 52, 354, px, true)
    out[#out + 1] = text(fit(label, 30, 30, 400, false), 748, 354, 30, false, TEXT, 6)
    track(out, 52, 384, 696, 12, dur > 0 and t / dur or 0)
    out[#out + 1] = text(clock(t), 52, 420, 23, false)
    out[#out + 1] = text("-" .. clock(dur - t), 748, 420, 23, false, TEXT, 6)
end

local function draw_subs(out)
    local rows = math.min(#subs, 5)
    local first = math.max(1, math.min(sub_at - 2, #subs - rows + 1))
    panel(out, 24, 24, 380, 28 + 48 * (rows + 1))
    out[#out + 1] = text("Sottotitoli", 52, 62, 27, true)
    for r = 1, rows do
        local i, y = first + r - 1, 62 + 48 * r
        if i == sub_at then out[#out + 1] = rect(36, y - 24, 356, 48, 10, WHITE, 0.2) end
        local name, px = fit(subs[i].name, 27, 22, 324, i == sub_at)
        out[#out + 1] = text(name, 52, y, px, i == sub_at)
    end
end

local function draw_full(out, title, lines)
    out[#out + 1] = rect(-OX, -OY, W + 2 * OX, H + 2 * OY, 0, INK, 1)
    out[#out + 1] = text(title, 56, 180, 42, true)
    for i, l in ipairs(lines) do out[#out + 1] = text(l, 56, 196 + i * 34, 25, false, SOFT) end
end

local function draw()
    local out, held = {}, serie_down and mp.get_time() - serie_down or 0
    if mode == "off" then
        draw_full(out, "Spengo la TV", PC and { "La posizione è salvata." }
            or { "La posizione è salvata. Per", "riaccendere premi la manopola serie." })
        track(out, 56, 300, 688, 16, 1)
    elseif held > HOLD then
        draw_full(out, "Continua a tenere premuto", { "La TV si spegne quando la barra è", "piena. Lascia per annullare." })
        track(out, 56, 300, 688, 16, (held - HOLD) / (HOLD_OFF - HOLD))
    else
        if mode == "home" then draw_home(out)
        elseif mode == "menu" and #shows == 0 and PC then
            draw_full(out, "Nessun video", { "In questa cartella non ci sono serie.", "Premi Invio per sceglierne un'altra." })
        elseif mode == "menu" and #shows == 0 then
            draw_full(out, "Nessuna serie", { "Dal PC apri la cartella di rete minitv,", "poi serie, e copia una cartella per", "ogni serie. Comparirà qui da sola." })
        elseif mode == "menu" then draw_menu(out)
        elseif mode == "pause" or seek_t > 0 then draw_pause(out)
        elseif mode == "play" and not ready and mp.get_time() - opened_t > 1 then
            panel(out, 24, 202, width("Mi collego…", 28, true) + 56, 76)
            out[#out + 1] = text("Mi collego…", 52, 240, 28, true)
        end
        if sub_t > 0 then draw_subs(out)
        elseif vol_t > 0 then
            local mute, vol = mp.get_property_bool("mute"), math.floor(mp.get_property_number("volume", 0) + 0.5)
            panel(out, 24, 24, 752, 76)
            out[#out + 1] = text(mute and "Muto" or "Volume", 52, 62, 28, true)
            track(out, 188, 56, 480, 12, mute and 0 or vol / 100)
            out[#out + 1] = text(tostring(vol), 748, 62, 28, true, TEXT, 6)
        elseif toast_t > 0 and mode == "play" then
            local s, px = fit(toast, 27, 22, 696, true)
            panel(out, 24, 24, width(s, px, true) + 56, 76)
            out[#out + 1] = text(s, 52, 62, px, true)
        end
    end
    local live = (mode == "play" or mode == "pause") and held <= HOLD
    mp.set_property_bool("sub-visibility", live)
    mp.set_property_number("sub-pos", (mode == "pause" or seek_t > 0) and 67 or 100)   -- sopra il riquadro della pausa
    local data = table.concat(out, "\n")
    if data ~= osd.data then osd.data = data osd:update() end
end

-- Comandi --------------------------------------------------------------------------------------------------

local glide
glide = mp.add_periodic_timer(1 / 60, function()
    slide = slide * 0.72
    if math.abs(slide) < 1 then slide = 0 glide:kill() end
    draw()
end, true)

local function turn(d)
    if mode == "off" then return end
    if mode == "home" then
        note, home_at = nil, (home_at - 1 + d) % #home + 1
    elseif mode ~= "menu" then open_menu()
    elseif #shows > 1 then
        local n, i = #shows, sel + d
        i = n >= 5 and (i - 1) % n + 1 or math.max(1, math.min(n, i))
        if i ~= sel then
            slide = d * 40 glide:resume()
            preview:kill() preview:resume()
        end
        sel, note = i, nil
    end
    idle_t = 0
    draw()
end

local function press()
    if sub_t > 0 then sub_t = 0
    elseif mode == "home" then
        local dir = home[home_at].dir
        if dir then open_folder(dir) elseif not asking then pick_folder() end
    elseif mode == "menu" then
        if shows[sel] then play(shows[sel]) elseif PC then open_home() end
    elseif mode == "play" then
        mode, paused_t = "pause", mp.get_time()
        mp.set_property_bool("pause", true)
        remember()
        save_state()
    elseif mode == "pause" then
        mode = "play"
        local x = playing()
        if x and x.live and mp.get_time() - paused_t > 20 then loaded = nil open(x, false) end   -- riparte da adesso
        mp.set_property_bool("pause", false)
    end
    draw()
end

local function volume(d)
    if mode == "off" then return end
    if sub_t > 0 then
        if d == 0 then sub_t = 0 save_state() else turn_subs(d) end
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

local function bind(k, name, fn, once) mp.add_forced_key_binding(k, name, fn, { repeatable = not once }) end
bind("UP", "serie-su", function() turn(-1) end)
bind("DOWN", "serie-giu", function() turn(1) end)
bind("LEFT", "volume-giu", function() volume(-1) end)
bind("RIGHT", "volume-su", function() volume(1) end)

mp.add_forced_key_binding("ENTER", "serie-premi", function(e)
    if mode == "off" then return end
    if e.event == "press" then press()
    elseif e.event == "down" then serie_down = mp.get_time()
    elseif e.event == "up" and serie_down then
        local held = mp.get_time() - serie_down
        serie_down = nil
        if held <= HOLD then press() else
            idle_t = 0
            mp.set_property_bool("pause", mode ~= "play")
            draw()
        end
    end
end, { complex = true })

mp.add_forced_key_binding("m", "volume-premi", function(e)
    if e.event == "press" then volume(0)
    elseif e.event == "down" then vol_down, vol_long = mp.get_time(), false
    elseif e.event == "up" and vol_down then
        vol_down = nil
        if not vol_long then volume(0) end
    end
end, { complex = true })

if PC then
    for _, k in ipairs { "a", "A" } do bind(k, "indietro-" .. k, function() seek(-10) end) end
    for _, k in ipairs { "d", "D" } do bind(k, "avanti-" .. k, function() seek(10) end) end
    for _, k in ipairs { "f", "F", "F11", "MBTN_LEFT_DBL" } do bind(k, "schermo-intero-" .. k, full_screen, true) end
    bind("ESC", "esci", function()
        if mp.get_property_bool("fullscreen") then mp.set_property_bool("fullscreen", false) else mp.command("quit") end
    end, true)
    for _, k in ipairs { "o", "O" } do bind(k, "cartella-" .. k, function() if mode ~= "off" and mode ~= "home" then open_home() save_state() end end, true) end
    bind("PGUP", "episodio-prima", function() skip(-1) end, true)
    bind("PGDWN", "episodio-dopo", function() skip(1) end, true)
end

local before, saved_at, scanned_at = mp.get_time(), 0, 0
mp.add_periodic_timer(0.05, function()
    local now = mp.get_time()
    local dt = now - before
    before = now
    vol_t, toast_t, sub_t, seek_t = vol_t - dt, toast_t - dt, sub_t - dt, seek_t - dt
    if vol_down and not vol_long and now - vol_down > 0.5 then
        vol_long = true
        if mode == "play" or mode == "pause" then open_subs() end
    end
    if serie_down and now - serie_down > HOLD then
        remember()
        mp.set_property_bool("pause", true)
        if now - serie_down >= HOLD_OFF then
            save_state()
            serie_down, mode, off_t = nil, "off", 0
        end
    end
    if mode == "play" then
        remember()
        if now - saved_at > 10 then saved_at = now save_state() end
    elseif mode == "menu" and not serie_down then
        if now > scanned_at then
            local first = #shows == 0
            scan()
            -- shortcut: rilegge tutto ogni volta; una cartella enorme viene riletta più di rado
            scanned_at = mp.get_time() + math.max(5, 50 * (mp.get_time() - now))
            if first and #shows > 0 then preview:resume() end
        end
        if from_play then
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
mp.register_event("shutdown", function() remember() save_state() end)

load_state()
mp.set_property_number("volume", saved.volume or 50)
resize()
if PC and saved.monitor then
    mp.set_property("fs-screen-name", saved.monitor)
    mp.set_property_bool("fullscreen", true)
end
if ROOT == "" then open_home() else open_folder(ROOT) end
draw()
