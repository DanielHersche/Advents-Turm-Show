-- Turm-Show Adventskerzen
-- Ablauf pro Zeitfenster: Intro (einmal) -> Loop (nahtlos, bis Fensterende) -> Outro (einmal) -> schwarz.
-- Welcher Kerzen-Satz (K1..K4) laeuft und wann, entscheidet der Dienst "service".
-- Er meldet dem Node den Ablaufplan (Satz, Start- und Endzeit, Filmlaengen) und die Uhrzeit.
-- Mehrere Tuerme laufen dadurch synchron, ohne miteinander zu reden (siehe "Synchronisation").
-- Optional: Vier-Ecken-Korrektur (Corner Pin) fuer die schraege Projektion auf den Turm.

gl.setup(NATIVE_WIDTH, NATIVE_HEIGHT)

----------------------------------------------------------------------------
-- Vier-Ecken-Korrektur (aus dem Paket "Eckenkorrektur" uebernommen)
----------------------------------------------------------------------------
local shader = resource.create_shader[[
    #ifdef GL_ES
    precision highp float;
    #endif
    uniform sampler2D Texture;
    varying vec2 TexCoord;
    uniform vec4 Color;
    uniform vec3 r0;
    uniform vec3 r1;
    uniform vec3 r2;
    uniform float soft;
    uniform float gain;
    void main() {
        // TexCoord hat den Ursprung unten links (y nach oben).
        // Die Eckwerte sind wie im Messraster gemeint: Ursprung oben links, y nach unten.
        vec3 p = vec3(TexCoord.x, 1.0 - TexCoord.y, 1.0);
        float w = dot(r2, p);
        vec2 s = vec2(dot(r0, p), dot(r1, p)) / w;
        float m = smoothstep(0.0, soft, s.x) * smoothstep(0.0, soft, s.y)
                * smoothstep(0.0, soft, 1.0 - s.x) * smoothstep(0.0, soft, 1.0 - s.y);
        if (w <= 0.0) m = 0.0;
        vec4 c = texture2D(Texture, clamp(vec2(s.x, 1.0 - s.y), 0.0, 1.0));
        gl_FragColor = vec4(c.rgb * gain * m, 1.0) * Color;
    }
]]

local function homography(q)
    local x0, y0, x1, y1, x2, y2, x3, y3 = unpack(q)
    local sx, sy = x0 - x1 + x2 - x3, y0 - y1 + y2 - y3
    local dx1, dx2, dy1, dy2 = x1 - x2, x3 - x2, y1 - y2, y3 - y2
    local den = dx1 * dy2 - dx2 * dy1
    if math.abs(den) < 1e-9 then return nil end
    local g = (sx * dy2 - dx2 * sy) / den
    local h = (dx1 * sy - sx * dy1) / den
    local a, b, c = x1 - x0 + g * x1, x3 - x0 + h * x3, x0
    local d, e, f = y1 - y0 + g * y1, y3 - y0 + h * y3, y0
    local m = {
        e - f * h, c * h - b, b * f - c * e,
        f * g - d, a - c * g, c * d - a * f,
        d * h - e * g, b * g - a * h, a * e - b * d,
    }
    local cx, cy = (x0 + x1 + x2 + x3) / 4, (y0 + y1 + y2 + y3) / 4
    if m[7] * cx + m[8] * cy + m[9] < 0 then
        for i = 1, 9 do m[i] = -m[i] end
    end
    return m
end

local IDENT = {1,0,0, 0,1,0, 0,0,1}
local H = IDENT
local soft, gain = 0.002, 1.0

local function warped(draw_fn)
    shader:use{
        r0 = {H[1], H[2], H[3]},
        r1 = {H[4], H[5], H[6]},
        r2 = {H[7], H[8], H[9]},
        soft = soft,
        gain = gain,
    }
    draw_fn()
    shader:deactivate()
end

local messraster = resource.load_image("messraster.png")
local pruefraster = resource.load_image("pruefraster.png")

----------------------------------------------------------------------------
-- Einstellungen
----------------------------------------------------------------------------
local fade = 1.0          -- Ueberblendung in Sekunden
local cut_at_loop_end = false -- true: Outro am Loop-Ende hart schneiden, false: bei Endzeit ueberblenden
local rotation = 0
local corner = false
local use_snapshot = false
local anzeige = "play"    -- play | measure | check | both
local sets = {}           -- sets[n] = {intro = file|nil, loop = file|nil, outro = file|nil}
local sets_sig = nil

----------------------------------------------------------------------------
-- Synchronisation
----------------------------------------------------------------------------
-- Alle Tuerme rechnen jeden Zeitpunkt aus derselben Systemuhr (NTP) und denselben Filmlaengen:
--   Intro-Start      = T (Fensterbeginn)
--   Loop-Durchgang k = T + Intro-Laenge + k * Loop-Laenge
--   Outro            = erste Loop-Grenze ab Endzeit E (bzw. genau E beim Ueberblenden)
-- Jeder Loop-Durchgang ist ein eigener, vorgeladener Film, der exakt an seiner Grenze startet.
-- So summieren sich kleine Abweichungen des Videodecoders nicht ueber den Abend auf.
local TOL = 0.1           -- so viele Sekunden zu spaet darf ein Start noch erfolgen, sonst naechste Grenze
local PRELOAD = 10        -- so viele Sekunden vor dem Start wird ein Film pausiert vorgeladen

-- Vom Dienst: Ablaufplan und Uhrzeit
local show = {n = 0, T = 0, E = 0, li = 0, ll = 0, open = false}
local clock_off = nil     -- Unix-Zeit minus sys.now()

local function wall(now)
    return now + clock_off
end

----------------------------------------------------------------------------
-- Wiedergabe-Zustand
----------------------------------------------------------------------------
-- idle -> intro -> loop -> outro -> idle   (ohne Outro: loop -> fadeout -> idle)
-- Abbruch ausserhalb des Plans (Satz gewechselt, Betriebsart umgestellt): ending -> outro/fadeout
local state = "idle"
local set_idx, run_T = 0, nil
local cur, nxt, prev = nil, nil, nil
local nxt_kind, nxt_at = nil, nil   -- was in nxt vorgeladen ist und wann es startet
local skip_until = 0                -- verpasste Startzeit: erst danach neu suchen
local loop_base, loop_k = 0, 0      -- Beginn Loop-Durchgang 0 (Unix-Zeit), laufender Durchgang
local fade_start, fade_len = 0, 0
local outro_end = nil               -- Ende des laufenden Outros (Unix-Zeit), nil = unbekannt

local function dispose(obj)
    if obj then obj:dispose() end
end

local function drop_nxt()
    dispose(nxt)
    nxt, nxt_kind, nxt_at = nil, nil, nil
end

local function reset()
    drop_nxt()
    dispose(cur); dispose(prev)
    cur, prev = nil, nil
    state, set_idx, run_T = "idle", 0, nil
end

local function load(file, looped, paused)
    return resource.load_video{
        file = file:copy(),
        looped = looped,
        paused = paused,
        audio = false,
    }
end

local function vstate(obj)
    local ok, st = pcall(obj.state, obj)
    if not ok then return "error" end
    return st
end

local function ready(obj)
    return obj and vstate(obj) ~= "loading"
end

local function done(obj)
    local st = vstate(obj)
    return st == "finished" or st == "error"
end

local function start(obj)
    if obj.start then pcall(obj.start, obj) end
end

-- neuen Film nach vorne holen, alten waehrend der Ueberblendung darunter behalten
local function bring_front(obj, len, now)
    dispose(prev)
    prev = cur
    cur = obj
    fade_start, fade_len = now, len
end

util.data_mapper{
    show = function(value)
        local f = {}
        for x in (value .. ","):gmatch("([^,]*),") do
            f[#f + 1] = tonumber(x) or 0
        end
        show = {
            n = f[1] or 0, T = f[2] or 0, E = f[3] or 0,
            li = f[4] or 0, ll = f[5] or 0, open = (f[6] or 0) > 0,
            lo = f[7] or 0,
        }
    end,
    clock = function(value)
        local t = tonumber(value)
        if not t then return end
        -- Die Meldung kommt immer etwas verspaetet an; der groesste Wert ist der genaueste.
        local o = t - sys.now()
        if not clock_off or math.abs(o - clock_off) > 0.5 then
            clock_off = o
        elseif o > clock_off then
            clock_off = o
        else
            clock_off = clock_off + (o - clock_off) * 0.02
        end
    end,
}

util.json_watch("config.json", function(c)
    fade = math.max(0, tonumber(c.fade) or 1.0)
    cut_at_loop_end = (tonumber(c.loop_length) or 0) > 0
    rotation = tonumber(c.rotation) or 0
    corner = c.corner and true or false
    use_snapshot = c.snapshot and true or false
    anzeige = c.anzeige or "play"
    soft = math.max(tonumber(c.soft) or 0.002, 0.00001)
    gain = tonumber(c.gain) or 1.0
    H = homography{
        c.ol_x or 0, c.ol_y or 0, c.or_x or 1, c.or_y or 0,
        c.ur_x or 1, c.ur_y or 1, c.ul_x or 0, c.ul_y or 1,
    } or IDENT

    local new, sig = {}, {}
    -- Satz 5/6 = Sonderprogramm S1 (Silvester) vor und nach Mitternacht
    local special = {[5] = {loop = "s1_loop", outro = "s1_outro"}, [6] = {loop = "s1_loop2"}}
    for n = 1, 6 do
        local s = {}
        for _, part in ipairs{"intro", "loop", "outro"} do
            local key = special[n] and special[n][part]
            if not special[n] then key = "k" .. n .. "_" .. part end
            local r = key and c[key]
            -- nur Videos zaehlen; das Platzhalterbild empty.png heisst "nicht gesetzt"
            if type(r) == "table" and r.type == "video" and r.asset_name then
                s[part] = resource.open_file(r.asset_name)
                sig[#sig + 1] = r.asset_name
            else
                sig[#sig + 1] = "-"
            end
        end
        new[n] = s
    end
    sig = table.concat(sig, "|")
    -- Nur bei geaenderten Filmen neu starten, nicht beim Nachstellen der Ecken
    if sig ~= sets_sig then
        reset()
        sets_sig = sig
    end
    sets = new
end)

----------------------------------------------------------------------------
-- Ablaufsteuerung
----------------------------------------------------------------------------
local function synced()
    return show.ll > 0
end

-- Beginn des Loops (Durchgang 0) fuer den aktuellen Plan
local function plan_base(s)
    return show.T + (s.intro and show.li or 0)
end

-- Zeitpunkt (Unix-Zeit), zu dem das Outro bzw. die Ausblendung beginnt
local function outro_time(s, base)
    if show.E <= 0 then return math.huge end
    if cut_at_loop_end and synced() and s.outro then
        local k = math.max(0, math.ceil((show.E - base) / show.ll - 1e-6))
        return base + k * show.ll
    end
    return show.E
end

-- Naechster moeglicher Einstieg: "intro" zur Startzeit oder "loop" an der naechsten Loop-Grenze
local function next_entry(w)
    local s = sets[show.n]
    local base = plan_base(s)
    local stop = outro_time(s, base)
    w = math.max(w, skip_until)
    if s.intro and w <= show.T + TOL then
        return "intro", show.T, base
    end
    if synced() then
        local k = math.max(0, math.ceil((w - TOL - base) / show.ll))
        local at = base + k * show.ll
        if at < stop then return "loop", at, base end
        return nil
    end
    -- Loop-Laenge unbekannt: nicht synchron, sofort beginnen
    if w < stop then return "loop", math.max(w, base), base end
    return nil
end

local function plan_changed()
    return show.n ~= set_idx or run_T == nil or math.abs(show.T - run_T) > 0.001
end

-- Abbruch ausserhalb des Plans: sofort ins Outro ueberblenden bzw. ausblenden
local function begin_abort(now)
    drop_nxt()
    local s = sets[set_idx]
    if s and s.outro then
        nxt, nxt_kind = load(s.outro, false, true), "outro"
        state = "ending"
    else
        bring_front(nil, fade, now)
        state = "fadeout"
    end
end

local function tick(now)
    if prev and now - fade_start >= fade_len then
        dispose(prev)
        prev = nil
    end
    if not clock_off then return end
    local w = wall(now)

    if state == "idle" then
        local s = sets[show.n]
        if show.n == 0 or not s or not s.loop then
            drop_nxt()
            return
        end
        local kind, at, base = next_entry(w)
        if not kind then
            drop_nxt()
            return
        end
        if nxt and (nxt_kind ~= kind or math.abs(nxt_at - at) > 0.001) then
            drop_nxt()
        end
        if not nxt and at - w <= PRELOAD then
            if kind == "intro" then
                nxt = load(s.intro, false, true)
            else
                nxt = load(s.loop, not synced(), true)
            end
            nxt_kind, nxt_at = kind, at
        end
        if nxt and w >= at then
            if show.open and ready(nxt) and w - at <= TOL then
                set_idx, run_T, loop_base = show.n, show.T, base
                start(nxt)
                if kind == "intro" then
                    bring_front(nxt, 0, now)
                    state = "intro"
                else
                    bring_front(nxt, fade, now)    -- Loop sanft einblenden
                    loop_k = synced() and math.floor((at - base) / show.ll + 0.5) or 0
                    if not synced() then loop_base = w end
                    state = "loop"
                end
                nxt, nxt_kind, nxt_at = nil, nil, nil
            else
                -- verpasst (Film nicht geladen oder Shutter noch zu): naechste Loop-Grenze
                skip_until = at + TOL + 0.001
                drop_nxt()
            end
        end

    elseif state == "intro" then
        if plan_changed() then return begin_abort(now) end
        local s = sets[set_idx]
        if not nxt then
            nxt, nxt_kind = load(s.loop, not synced(), true), "loop"
        end
        local due
        if show.li > 0 then
            due = w >= loop_base
        else
            due = done(cur)                     -- Intro-Laenge unbekannt: nach Filmende
        end
        if due and ready(nxt) then
            start(nxt)
            bring_front(nxt, 0, now)
            nxt, nxt_kind = nil, nil
            if show.li <= 0 then loop_base = w end
            loop_k = 0
            state = "loop"
        end

    elseif state == "loop" then
        if plan_changed() then return begin_abort(now) end
        local s = sets[set_idx]
        local stop = outro_time(s, loop_base)
        local nb = synced() and (loop_base + (loop_k + 1) * show.ll) or math.huge
        local kind, at
        if stop <= nb then
            kind, at = "outro", stop
        else
            kind, at = "loop", nb
        end
        if nxt and nxt_kind ~= kind then drop_nxt() end

        if kind == "outro" then
            if s.outro and not nxt and at - w <= PRELOAD then
                nxt, nxt_kind = load(s.outro, false, true), "outro"
            end
            if w >= at then
                if not s.outro then
                    bring_front(nil, fade, now)
                    state = "fadeout"
                elseif ready(nxt) then
                    start(nxt)
                    bring_front(nxt, cut_at_loop_end and 0 or fade, now)
                    nxt, nxt_kind = nil, nil
                    outro_end = (show.lo or 0) > 0 and at + show.lo or nil
                    state = "outro"
                end
            end
        else
            if not nxt and at - w <= PRELOAD then
                nxt, nxt_kind = load(s.loop, false, true), "loop"
            end
            if w >= at then
                if ready(nxt) then
                    start(nxt)
                    bring_front(nxt, 0, now)    -- harter Schnitt an der Loop-Grenze
                    nxt, nxt_kind = nil, nil
                else
                    drop_nxt()                  -- nicht rechtzeitig geladen: Durchgang auslassen
                end
                loop_k = loop_k + 1
            end
        end

    elseif state == "ending" then
        if ready(nxt) then
            start(nxt)
            bring_front(nxt, fade, now)
            nxt, nxt_kind = nil, nil
            outro_end = nil
            state = "outro"
        end

    elseif state == "outro" then
        -- Laeuft nach dem Outro schon eine andere Show (z.B. Satzwechsel um Mitternacht), wird
        -- deren Loop vorgeladen und am Ende des Outros (letzte 1.5 s) nahtlos eingeschnitten.
        local s = sets[show.n]
        if outro_end and show.n ~= 0 and s and s.loop and synced() and plan_changed() then
            local base = plan_base(s)
            local k = math.max(0, math.ceil((outro_end - 1.5 - base) / show.ll))
            local at = base + k * show.ll
            if at < outro_time(s, base) and at <= outro_end then
                if not nxt and at - w <= PRELOAD and w < at then
                    nxt, nxt_kind, nxt_at = load(s.loop, false, true), "loop", at
                end
                if nxt and w >= at and show.open and ready(nxt) then
                    set_idx, run_T, loop_base, loop_k = show.n, show.T, base, k
                    start(nxt)
                    bring_front(nxt, 0, now)
                    nxt, nxt_kind, nxt_at = nil, nil, nil
                    state = "loop"
                    return
                end
            end
        end
        if done(cur) then
            drop_nxt()
            dispose(cur); dispose(prev)
            cur, prev = nil, nil
            state, set_idx, run_T = "idle", 0, nil
        end

    elseif state == "fadeout" then
        if not prev then
            state, set_idx, run_T = "idle", 0, nil
        end
    end
end

----------------------------------------------------------------------------
-- Zeichnen
----------------------------------------------------------------------------
local function layers(now)
    local t = 1
    if fade_len > 0 then
        t = math.min(1, math.max(0, (now - fade_start) / fade_len))
    end
    local list = {}
    if prev then
        list[#list + 1] = {prev, cur and 1 or (1 - t)}
    end
    if cur and ready(cur) then
        list[#list + 1] = {cur, t}
    end
    return list
end

local function apply_rotation()
    local w, h = WIDTH, HEIGHT
    if rotation == 90 then
        gl.translate(WIDTH, 0)
        gl.rotate(90, 0, 0, 1)
        w, h = HEIGHT, WIDTH
    elseif rotation == 180 then
        gl.translate(WIDTH, HEIGHT)
        gl.rotate(180, 0, 0, 1)
    elseif rotation == 270 then
        gl.translate(0, HEIGHT)
        gl.rotate(270, 0, 0, 1)
        w, h = HEIGHT, WIDTH
    end
    return w, h
end

function node.render()
    gl.clear(0, 0, 0, 1)
    local now = sys.now()
    tick(now)

    if anzeige == "measure" then
        messraster:draw(0, 0, WIDTH, HEIGHT)
        return
    end

    local list = layers(now)

    if corner then
        local function content()
            if anzeige ~= "check" then
                for _, l in ipairs(list) do
                    l[1]:draw(0, 0, WIDTH, HEIGHT, l[2])
                end
            end
            if anzeige == "check" then
                pruefraster:draw(0, 0, WIDTH, HEIGHT)
            elseif anzeige == "both" then
                pruefraster:draw(0, 0, WIDTH, HEIGHT, 0.5)
            end
        end
        if use_snapshot then
            -- Ausweichweg: erst normal zeichnen, dann das Gesamtbild verzerren
            content()
            local snap = resource.create_snapshot()
            gl.clear(0, 0, 0, 1)
            warped(function() snap:draw(0, 0, WIDTH, HEIGHT) end)
            snap:dispose()
        else
            warped(content)
        end
    else
        gl.pushMatrix()
        local w, h = apply_rotation()
        if anzeige ~= "check" then
            for _, l in ipairs(list) do
                util.draw_correct(l[1], 0, 0, w, h, l[2])
            end
        end
        if anzeige == "check" then
            util.draw_correct(pruefraster, 0, 0, w, h)
        elseif anzeige == "both" then
            util.draw_correct(pruefraster, 0, 0, w, h, 0.5)
        end
        gl.popMatrix()
    end
end
