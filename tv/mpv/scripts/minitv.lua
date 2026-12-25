-- Mini TV: menu delle serie, ripresa, volume e sottotitoli, disegnati sopra mpv.
-- Le misure sono in pixel di uno schermo 800x480 e si adattano a ogni finestra.
local mp = require "mp"
local msg = require "mp.msg"
local utils = require "mp.utils"
local assdraw = require "mp.assdraw"

local ROOT = os.getenv("MINITV_SERIE") or ""
local PC = os.getenv("MINITV_PC")       -- versione per PC: avanti e indietro, schermo intero
local STATE = os.getenv("MINITV_STATO") or "stato.json"
local PHOTOS = STATE:match("^(.*/)") or ""     -- l'ultimo fotogramma di serie da link e canali sta accanto allo stato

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
local BACK, LONG_PAUSE = 5, 60          -- secondi ripetuti alla ripresa, dopo una pausa almeno così lunga

local shows = {}                        -- { name =, dir =, eps = { percorsi relativi o link }, titles = { [link] = titolo }, live = }
local saved = { serie = {} }            -- posizione, durata, sottotitoli e audio di ogni serie
local mode = "menu"                     -- menu, play, pause, off
local at, sel = nil, 1                  -- serie in riproduzione (nome) e riga scelta nel menu
local pick                              -- episodio scelto nel menu ma non ancora confermato
local from_play = false                 -- il menu è stato aperto durante un episodio
local loaded, ready = nil, false        -- file caricato, e se la sua posizione è affidabile
local note, toast = nil, nil
local vol_t, toast_t, sub_t, idle_t, off_t, seek_t = 0, 0, 0, 0, 0, 0
local kind, subs, sub_at = "sub", {}, 1      -- elenco aperto: "sub" (sottotitoli) o "audio"
local serie_down, was_paused, vol_down, vol_long    -- istante di pressione delle due manopole
local slide = 0
local cut_path, cut_t                   -- dove si è interrotto l'ultimo link
local opened_t, paused_t = 0, nil            -- quando è stato aperto il file, e quando è iniziata la pausa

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
        if pattern:sub(1, 1) == "^" then return a, b, c, d end
    end
end

-- Dal percorso di un file ricava l'etichetta ("S01E05") e, se c'è, il titolo.
local function describe(path, is_title)
    local folder, name = "", path
    if not is_title then
        folder, name = path:match("^(.-)([^/]+)$")
        name = name:gsub("%.%w+$", "")
    end
    name = name:gsub("%b[]", " ")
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
    title = title:gsub("^[%s%-_:./]+", ""):gsub("[%s%-_:.]+$", "")
    local function num(d) return math.min(tonumber(d), 99999) end     -- numeri enormi fermerebbero Lua 5.2
    local label = s and ("S%02dE%02d"):format(num(s), num(e)) or ("Episodio %d"):format(num(e))
    return label, title ~= "" and title or nil
end

local function is_link(s) return s:find("^%a[%w+.-]*://") ~= nil end

-- Etichetta e titolo dell'episodio i di una serie.
local function episode(x, i)
    local e = x.eps[i]
    if x.live then return "In diretta" end
    if not is_link(e) then return describe(e) end
    if x.titles[e] then
        local label, title = describe(x.titles[e], true)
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
    if type(data) == "table" and type(data.serie) == "table" then
        saved = data
        -- Una tabella vuota viene letta come elenco, e un elenco si salva senza i nomi delle serie.
        if not next(saved.serie) then saved.serie = {} end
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

-- Legge i link di un file .m3u: { url =, title = }. Un link a un file video è un episodio, ogni altro è un canale (anche .ts, usato dalle dirette).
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

local function index_of(name)
    for i, x in ipairs(shows) do if x.name == name then return i end end
end

local names = {}    -- nomi già usati nel menu

-- Aggiunge al menu una serie (video e link a episodi) e i canali trovati nella stessa cartella.
local function add(name, dir, eps, lists)
    table.sort(eps, natural)
    table.sort(lists, natural)
    local links, live, titles = {}, {}, {}
    for _, f in ipairs(lists) do read_list(dir .. "/" .. f, links, live) end
    local seen = {}
    for _, e in ipairs(links) do    -- un link ripetuto farebbe girare in tondo la serie
        if not seen[e.url] then seen[e.url], eps[#eps + 1], titles[e.url] = true, e.url, e.title end
    end
    local function put(x)
        local n, base = 1, x.name
        while names[x.name] do n = n + 1 x.name = base .. " " .. n end
        names[x.name] = true
        shows[#shows + 1] = x
    end
    if #eps > 0 then put { name = name, dir = dir, eps = eps, titles = titles } end
    for _, c in ipairs(live) do
        put { name = #live == 1 and #eps == 0 and name or c.title or name, dir = dir, eps = { c.url }, live = true }
    end
end

local function scan()
    local chosen = shows[sel] and shows[sel].name
    shows, names = {}, {}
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
    if not index_of(chosen) then pick = nil end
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
        for i, f in ipairs(x.eps) do if f == m.file then return i, m.t or 0 end end
        local k = key(m.file)
        for i, f in ipairs(x.eps) do
            if key(f) > k and not is_link(f) and not is_link(m.file) then return i, 0 end
        end
    end
    return 1, 0
end

-- Episodio mostrato nel menu: quello scelto girando la manopola del volume, o quello a cui è arrivata la serie.
local function shown(x)
    local i, t = current(x)
    for n, e in ipairs(x.eps) do if e == pick and n ~= i then return n, 0 end end
    return i, t
end

local function playing() return at and shows[index_of(at) or 0] end

-- Riproduzione --------------------------------------------------------------------------------------

local function open(x, paused, back)
    local i, t = shown(x)
    t = math.max(0, t - (back or 0))
    local path = is_link(x.eps[i]) and x.eps[i] or x.dir .. "/" .. x.eps[i]
    if path ~= loaded or back and not ready then
        loaded, ready, opened_t = path, false, mp.get_time()
        sub_t = 0       -- l'elenco delle tracce era dell'altro file
        mp.set_property("start", t > 0 and tostring(t) or "none")   -- una diretta parte da adesso, non da zero
        mp.set_property("sid", "auto")
        mp.set_property("aid", "auto")
        mp.commandv("loadfile", path)
    elseif back then
        mp.commandv("seek", t, "absolute+exact")
    end
    mp.set_property_bool("pause", paused)
end

-- Il nome di un canale viene dal file .m3u e può contenere barre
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
    -- Un link è lento ad aprirsi: al suo posto si mostra il fotogramma salvato, se è di questo episodio.
    local saved_photo = memory(x).foto == e and utils.file_info(photo(x))
    -- Un avviso vuol dire che il link è appena fallito: non si riprova da soli.
    if t > 0 and not saved_photo and not note then return open(x, true) end
    loaded, ready = nil, false
    if saved_photo and (t > 0 or x.live) then
        mp.set_property("start", "none")
        mp.set_property_bool("pause", true)
        mp.commandv("loadfile", photo(x))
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

-- Quando si smette di guardare: posizione e, per i link, il fotogramma da mostrare nel menu.
local function store()
    remember()
    local x = playing()
    local e = x and ready and (mode == "play" or mode == "pause") and x.eps[(current(x))]
    if e and is_link(e) then
        memory(x).foto = mp.commandv("screenshot-to-file", photo(x), "video") and e or nil
    end
    save_state()
end

local function open_menu()
    store()
    from_play, note, pick, sub_t, idle_t = mode == "play", nil, nil, 0, 0
    mode = "menu"
    local x = playing()
    if not (x and x.live) then mp.set_property_bool("pause", true) end   -- una diretta va avanti dietro il menu
    scan()
    sel = index_of(at) or sel
    preview:kill() preview:resume()
end

local function play(x)
    local away = at ~= x.name or paused_t and mp.get_time() - paused_t > LONG_PAUSE
    at, saved.ultima, mode, note, pick = x.name, x.name, "play", nil, nil
    preview:kill()
    if x.live and paused_t and mp.get_time() - paused_t > 20 then loaded = nil end     -- riparte da adesso
    paused_t = nil
    local m = memory(x)
    local i, t = current(x)
    m.file, m.t = x.eps[i], t
    open(x, false, away and not x.live and t > 0 and BACK or nil)
end

-- Passa all'episodio dopo; a fine serie riparte dal primo e torna al menu.
local function advance(broken)
    local path = loaded
    loaded, ready = nil, false
    scan()      -- nel frattempo può essere arrivato un episodio nuovo
    local x = playing()
    if not x then return open_menu() end
    local m, i = memory(x), (current(x))
    local link = is_link(x.eps[i])
    -- Se la rete cade, per mpv è una fine normale. Due volte nello stesso punto: è la durata dichiarata a essere sbagliata.
    local cut = link and not broken and m.dur and m.t < m.dur - 30 and not (cut_path == path and math.abs(m.t - cut_t) < 5)
    if cut then cut_path, cut_t = path, m.t end
    local f = broken and not link and path and io.open(path, "r")
    if f then f:close() end
    if x.live or cut or broken and not f then     -- la posizione resta dov'era
        open_menu()
        from_play = false
        note = not link and "Non riesco a leggere il file, riprova tra poco"
            or broken and "Non riesco ad aprirlo: controlla link e rete" or "La trasmissione si è interrotta"
        return
    end
    if x.eps[i] ~= m.file then     -- file cancellato: il successivo, se c'è, è già quello trovato
        local found = i > 1 or not is_link(m.file) and key(x.eps[1]) > key(m.file)
        i = found and i - 1 or #x.eps
    end
    local label = broken and episode(x, i)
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

mp.register_event("playback-restart", function()
    local x = playing()     -- una diretta può essere un elenco che rimanda a un altro indirizzo
    ready = loaded ~= nil and (mp.get_property("path") == loaded or x ~= nil and x.live == true)
end)
mp.register_event("end-file", function(e)
    if e.reason ~= "eof" and e.reason ~= "error" then return end
    if mode == "play" then advance(e.reason == "error") else loaded, ready = nil, false end
end)

-- Versione PC: spostamenti ---------------------------------------------------------------------------

local function seek(secs)
    local x = playing()
    if mode ~= "play" and mode ~= "pause" or x and x.live then return end
    mp.commandv("seek", secs, "relative+exact")
    seek_t = 2
end

-- Lo schermo intero riguarda il monitor dove si trova la finestra, e viene ricordato per la volta dopo:
-- lo rimette il file di avvio, perché da qui, mentre la finestra si apre, mpv può sbagliare monitor.
local function full_screen()
    local on = not mp.get_property_bool("fullscreen")
    if on then mp.set_property("fs-screen-name", "") end
    mp.set_property_bool("fullscreen", on)
    saved.monitor = on and (mp.get_property_native("display-names") or {})[1] or nil
    save_state()
end

local function skip(d)
    if mode == "menu" or mode == "off" then return end
    scan()
    local x = playing()
    if not x then return end
    local now = current(x)
    if d > 0 and x.eps[now] ~= memory(x).file then now = now - 1 end     -- episodio cancellato: quello trovato è già il successivo
    local i = now + d
    if i > #x.eps or x.live then return end
    local m = memory(x)
    m.file, m.t, m.dur = x.eps[math.max(1, i)], 0, nil
    loaded, seek_t = nil, 0
    play(x)
    local label, title = episode(x, math.max(1, i))
    toast, toast_t = label .. ", " .. (title or x.name), 4
end

-- Sottotitoli e audio ----------------------------------------------------------------------------------

local PROP = { sub = "sid", audio = "aid" }

local function tracks(what)
    local list, seen = what == "sub" and { { name = NONE, id = "no" } } or {}, {}
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == what then
            local lang = LANG[t.lang or ""]
            -- Il titolo di una traccia audio di solito dice il formato ("AC3 5.1"), non la lingua.
            local name = what == "audio" and lang or t.title or lang or t.lang or "Traccia"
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
    if not x then return end
    for what, prop in pairs(PROP) do
        local want = memory(x)[what]
        for _, s in ipairs(want and tracks(what) or {}) do if s.name == want then mp.set_property(prop, s.id) end end
    end
end)

local function open_tracks(what)
    kind, subs, sub_at = what, tracks(what), 1
    for i, s in ipairs(subs) do if s.on then sub_at = i end end
    sub_t, vol_t, toast_t = 6, 0, 0
end

local function turn_subs(d)
    sub_at = (sub_at - 1 + d) % #subs + 1
    sub_t = 6
    mp.set_property(PROP[kind], subs[sub_at].id)
    local x = playing()
    if x then memory(x)[kind] = subs[sub_at].name end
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
    while #s > 0 and width(s .. "…", px, bold) > max do s = s:gsub("[%z\1-\127\192-\255]?[\128-\191]*$", "") end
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
    local i, t = shown(x)
    local m, label, title = memory(x), episode(x, i)
    local info = "Inizia da " .. label .. (pick and title and ", " .. title or "")
    if x.live then info = "In diretta" end
    if t > 5 and m.dur then info = ("Riprendi %s, mancano %d min"):format(label, math.max(1, math.ceil((m.dur - t) / 60))) end
    local left = math.ceil(MENU_BACK - idle_t)
    draw_list(out, shows, sel, note or info, not x.live and (m.dur and t / m.dur or 0) or nil,
        from_play and playing() and left <= MENU_WARN and "Torno all'episodio tra " .. left
        or PC and "Invio avvia, ← → cambia episodio, F schermo intero" or "In alto le serie, in basso gli episodi, premi per avviare")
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
    out[#out + 1] = text(kind == "sub" and "Sottotitoli" or "Audio", 52, 62, 27, true)
    if kind == "sub" and #tracks("audio") > 1 then out[#out + 1] = text("Premi: audio", 384, 62, 21, false, SOFT, 6) end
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
    -- Senza un video aperto mpv lascia a schermo i resti di quello prima
    if not mp.get_property_native("video-params") then out[1] = rect(-OX, -OY, W + 2 * OX, H + 2 * OY, 0, BLACK, 1) end
    if mode == "off" then
        draw_full(out, "Spengo la TV", PC and { "La posizione è salvata." }
            or { "La posizione è salvata. Per", "riaccendere premi la manopola serie." })
        track(out, 56, 300, 688, 16, 1)
    elseif held > HOLD then
        draw_full(out, "Continua a tenere premuto", { "La TV si spegne quando la barra è", "piena. Lascia per annullare." })
        track(out, 56, 300, 688, 16, (held - HOLD) / (HOLD_OFF - HOLD))
    else
        if mode == "menu" and #shows == 0 and PC then
            draw_full(out, "Nessuna serie", { "Metti una cartella per ogni serie in", (fit(ROOT, 25, 25, 688, false)), "Compariranno qui da sole." })
        elseif mode == "menu" and #shows == 0 then
            draw_full(out, "Nessuna serie", { "Dal PC apri la cartella di rete MiniTV", "e copia una cartella per ogni serie.", "Compariranno qui da sole." })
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
    if mode ~= "menu" then open_menu()
    elseif #shows > 1 then
        local n, i = #shows, sel + d
        i = n >= 5 and (i - 1) % n + 1 or math.max(1, math.min(n, i))
        if i ~= sel then
            slide = d * 40 glide:resume()
            preview:kill() preview:resume()
            pick = nil
        end
        sel, note = i, nil
    end
    idle_t = 0
    draw()
end

-- Nel menu la manopola del volume sceglie l'episodio, che cambia solo su conferma.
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
mp.add_forced_key_binding("CLOSE_WIN", "chiudi", quit)

local function bind(k, name, fn, once) mp.add_forced_key_binding(k, name, fn, { repeatable = not once }) end
bind("UP", "serie-su", function() turn(-1) end)
bind("DOWN", "serie-giu", function() turn(1) end)
bind("LEFT", "volume-giu", function() volume(-1) end)
bind("RIGHT", "volume-su", function() volume(1) end)

mp.add_forced_key_binding("ENTER", "serie-premi", function(e)
    if mode == "off" then return end
    if e.event == "press" then press()
    elseif e.event == "down" then serie_down, was_paused = mp.get_time(), mp.get_property_bool("pause")
    elseif e.event == "up" and serie_down then
        local held = mp.get_time() - serie_down
        serie_down = nil
        if held <= HOLD then press() else
            idle_t = 0
            mp.set_property_bool("pause", was_paused)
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
        -- Il monitor resta ricordato: lo dimentica solo F
        if mp.get_property_bool("fullscreen") then mp.set_property_bool("fullscreen", false) else quit() end
    end, true)
    bind("PGUP", "episodio-prima", function() skip(-1) end, true)
    bind("PGDWN", "episodio-dopo", function() skip(1) end, true)
else
    bind("ESC", "esci", quit, true)
end

local before, saved_at, scanned_at = mp.get_time(), 0, 0
mp.add_periodic_timer(0.05, function()
    local now = mp.get_time()
    local dt = now - before
    before = now
    vol_t, toast_t, sub_t, seek_t = vol_t - dt, toast_t - dt, sub_t - dt, seek_t - dt
    if vol_down and not vol_long and now - vol_down > 0.5 then
        vol_long = true
        if mode == "play" or mode == "pause" then open_tracks("sub") end
    end
    if serie_down and now - serie_down > HOLD then
        remember()
        mp.set_property_bool("pause", true)
        if now - serie_down >= HOLD_OFF then
            store()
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
scan()
sel = index_of(saved.ultima) or 1
if #shows > 0 then preview:resume() end
draw()
