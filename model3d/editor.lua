----------------------------------------------------------------------
-- Model 3D: the 3D view window
--
-- The sprite is the texture. The model lives in the sprite's user
-- properties ("model3d"), written inside Aseprite transactions, so
-- Edit > Undo/Redo and File > Save cover the mesh and the texture alike.
--
-- Painting (Pencil, Eraser, Paint Bucket, Eyedropper active):
--   Left paint on the model, Alt+Left pick color, Ctrl+Wheel brush size
-- Modelling (any other tool, e.g. Move), Blender-style keys:
--   Left select (Shift adds), drag a box, double-click selects linked
--   Tab object/edit mode, 1/2/3 vertex/edge/face select (edit mode)
--   G/R/S grab/rotate/scale: X/Y/Z axis, Shift+X/Y/Z plane, type a value,
--     click/Enter confirm, Esc/right-click cancel, Ctrl toggles snapping
--   O proportional editing (wheel while moving sets its reach)
--   E extrude, I inset, Ctrl+R loop cut (wheel = cuts), M merge,
--   F fill (face from vertices), Ctrl+M mirror then X/Y/Z,
--   Shift+A add shape, Shift+D duplicate, Ctrl+D duplicate in place,
--   X/Delete delete, N flip normals, P separate/join, Ctrl+J join, U unwrap
--   A select all, Ctrl+I invert, Ctrl+= / Ctrl+- grow/shrink, L linked
--   H hide, Shift+H hide others, Alt+H reveal, -/= grid size
-- View: Right/Middle drag, Space+Left or drag the gizmo to orbit, + Shift
--   pan, Wheel zoom, Numpad 1/3/7 front/right/top (Ctrl opposite; the top
--   row 1/3/7 too in object mode), click a gizmo axis, 5 persp/ortho,
--   Home or . frame, Z cycles textured/solid/wire shading, Shift+Z
--   wireframe, Alt+Z x-ray
----------------------------------------------------------------------
local floor, ceil, sqrt, abs, min, max, huge, pi = math.floor, math.ceil, math.sqrt, math.abs, math.min, math.max, math.huge, math.pi
local sin, cos, rad, deg, atan = math.sin, math.cos, math.rad, math.deg, math.atan

local core = MODEL3D_CORE
local view = MODEL3D_VIEW
local LT = MODEL3D_LOOPTOOLS
local TL = MODEL3D_TEXLAYERS -- one texture layer per shape
local pc = app.pixelColor
local rgba = pc.rgba
local PROP = "model3d"

local Ed = {}
local E = nil -- state of the open window
local dlg = nil

local function clamp(v, a, b) if v < a then return a elseif v > b then return b end return v end

----------------------------------------------------------------------
-- Texture
----------------------------------------------------------------------
local function readTexture(spr, frameNo)
  local img = Image(spr.spec)
  img:drawSprite(spr, clamp(frameNo or 1, 1, #spr.frames))
  local w, h = img.width, img.height
  local tex = {}
  local mode = img.colorMode
  if mode == ColorMode.RGB then
    local bytes, unpack = img.bytes, string.unpack
    for i = 1, w * h do tex[i] = unpack("<I4", bytes, i * 4 - 3) end
  elseif mode == ColorMode.GRAY then
    local i = 1
    for y = 0, h - 1 do for x = 0, w - 1 do
      local v = img:getPixel(x, y)
      local g = pc.grayaV(v)
      tex[i] = rgba(g, g, g, pc.grayaA(v)); i = i + 1
    end end
  else
    local pal, ti = spr.palettes[1], spr.transparentColor
    local lut = {}
    for c = 0, #pal - 1 do
      local col = pal:getColor(c)
      lut[c] = rgba(col.red, col.green, col.blue, col.alpha)
    end
    local i = 1
    for y = 0, h - 1 do for x = 0, w - 1 do
      local v = img:getPixel(x, y)
      tex[i] = (v == ti) and 0 or (lut[v] or 0); i = i + 1
    end end
  end
  return tex, w, h
end

----------------------------------------------------------------------
-- Model storage
----------------------------------------------------------------------
-- A sprite without a saved model starts as a box (3D sprites made with
-- File > New) or as a flat plane from the selection mask / whole canvas.
local function defaultModel(spr)
  local p = spr.properties(PROP)
  local m = core.newModel()
  local sx, sy, sz = tonumber(p.sx), tonumber(p.sy), tonumber(p.sz)
  if sx and sy and sz then
    m.objects[1] = core.box(sx, sy, sz, 0, 0, 0, 0, 0)
  else
    local full = Rectangle(0, 0, spr.width, spr.height)
    local b = full
    if not spr.selection.isEmpty then
      b = spr.selection.bounds:intersect(full)
      if b.isEmpty then b = full end
    end
    m.objects[1] = core.planeFromRect(b.x, b.y, b.width, b.height)
  end
  return m
end

-- A new 3D sprite (File > New > 3D Sprite, Model3D.new) gets its box saved
-- right away, as "Cube" on its own texture layer. One undo step; needs spr
-- to be the active sprite. Returns true when it did something.
function Ed.setupSprite(spr)
  local p = spr.properties(PROP)
  if not (tonumber(p.sx) and tonumber(p.sy) and tonumber(p.sz)) then return false end
  if type(p.mesh) == "string" and #p.mesh > 0 then return false end
  if app.sprite ~= spr then return false end
  app.transaction("3D Model Setup", function()
    local m = defaultModel(spr)
    TL.setupFresh(spr, m)
    p.mesh = core.serialize(m)
    p.rev = (tonumber(p.rev) or 0) + 1
  end)
  return true
end

function Ed.loadModel(spr)
  local p = spr.properties(PROP)
  if type(p.mesh) == "string" and #p.mesh > 0 then
    local m = core.deserialize(p.mesh)
    if #m.objects > 0 then return m, tonumber(p.rev) or 0 end
  end
  return defaultModel(spr), tonumber(p.rev) or 0
end

-- Must run inside app.transaction (so it is undoable)
local function writeModel()
  local p = E.sprite.properties(PROP)
  E.rev = (tonumber(p.rev) or 0) + 1
  p.mesh = core.serialize(E.model)
  p.rev = E.rev
end

local function say(msg) if E then E.message = msg end end

local function canEdit()
  if app.sprite ~= E.sprite then
    say("Switch to this model's sprite tab to edit it")
    return false
  end
  return true
end

local function markDirty() E.renderDirty = true end

-- Runs fn and saves the model, all as one undo step
local function commit(label, fn)
  if not canEdit() then return false end
  local ok, err = true, nil
  app.transaction(label, function()
    if fn then ok, err = pcall(fn) end
    if ok then writeModel() end
  end)
  markDirty()
  if not ok then say(tostring(err)) end
  return ok
end

----------------------------------------------------------------------
-- Selection helpers
----------------------------------------------------------------------
local function activeObj() return E.model.objects[E.active] end

local function clearSel() E.selV, E.selF = {}, {} end

local function selectedFaces()
  local o = activeObj()
  if not o then return {} end
  if E.selMode == "face" then return E.selF end
  return core.facesUsingVerts(o, E.selV, true)
end

local function selectedVerts()
  local o = activeObj()
  if not o then return {} end
  if E.selMode == "face" then return core.vertsOfFaces(o, E.selF) end
  return E.selV
end

local function anySelected(t) return next(t) ~= nil end

-- (obj, vertex index) pairs affected by a transform
local function transformTargets()
  local list = {}
  if E.mode == "edit" then
    local o = activeObj()
    if o then for vi in pairs(selectedVerts()) do list[#list + 1] = { o, vi } end end
  else
    for oi in pairs(E.selObjs) do
      local o = E.model.objects[oi]
      if o then for vi = 1, #o.verts do list[#list + 1] = { o, vi } end end
    end
  end
  return list
end

----------------------------------------------------------------------
-- Camera
----------------------------------------------------------------------
local function frameSelection(all)
  local x0, y0, z0, x1, y1, z1
  if not all and E.mode == "edit" and anySelected(selectedVerts()) then
    local o = activeObj()
    x0, y0, z0, x1, y1, z1 = huge, huge, huge, -huge, -huge, -huge
    for vi in pairs(selectedVerts()) do
      local v = o.verts[vi]
      x0, y0, z0 = min(x0, v[1]), min(y0, v[2]), min(z0, v[3])
      x1, y1, z1 = max(x1, v[1]), max(y1, v[2]), max(z1, v[3])
    end
  elseif not all and E.mode == "object" and anySelected(E.selObjs) then
    x0, y0, z0, x1, y1, z1 = core.bounds(E.model, E.selObjs)
  end
  if not x0 then x0, y0, z0, x1, y1, z1 = core.bounds(E.model) end
  local c = E.cam
  if not x0 then c.tx, c.ty, c.tz, c.dist = 0, 0, 0, 40; return end
  c.tx, c.ty, c.tz = (x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2
  -- fit the bounding sphere in the view, also when the view is tall and narrow
  local radius = max(2, sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2 + (z1 - z0) ^ 2) / 2)
  local aspect = E.aspect or 1.4 -- width / height of the 3D view
  c.dist = radius / sin(c.fov / 2) * 1.1 * max(1, 1 / aspect)
  markDirty()
end

local function setView(yawDeg, pitchDeg)
  E.cam.yaw, E.cam.pitch = rad(yawDeg), rad(pitchDeg)
  markDirty()
end

----------------------------------------------------------------------
-- Painting
----------------------------------------------------------------------
local PAINT_TOOLS = { pencil = true, eraser = true, paint_bucket = true, eyedropper = true }

local function toolId() return app.tool and app.tool.id or "" end
local function isPaintTool() return PAINT_TOOLS[toolId()] == true end

-- Where paint on object o goes: its own layer, else the active layer
local function paintLayer(o)
  local own = o and TL.of(E.sprite, o)
  local layer = own or app.layer
  if not layer or not layer.isImage or layer.isTilemap or not layer.isEditable or not TL.visible(layer) then
    say(own and ('Layer "' .. own.name .. '" is hidden or locked') or "Paint needs a visible, unlocked image layer")
    return nil
  end
  return layer
end

-- Pixel value to write for the current color mode
local function paintValue(erase, layer)
  local spr = E.sprite
  local mode = spr.colorMode
  if erase then
    if layer.isBackground then
      local c = app.bgColor
      if mode == ColorMode.RGB then return c.rgbaPixel
      elseif mode == ColorMode.GRAY then return c.grayPixel
      else return c.index end
    end
    if mode == ColorMode.INDEXED then return spr.transparentColor end
    return 0
  end
  local c = app.fgColor
  if mode == ColorMode.RGB then return c.rgbaPixel
  elseif mode == ColorMode.GRAY then return c.grayPixel
  else return c.index end
end

local function previewValue(erase)
  if erase then return 0 end
  local c = app.fgColor
  return rgba(c.red, c.green, c.blue, c.alpha)
end

-- Texels covered by the current brush centered on texel (tx, ty)
local function brushTexels(tx, ty, fn)
  local b = app.brush
  local size = max(1, b.size or 1)
  local r = (size - 1) / 2
  local x0 = tx - floor(r)
  local y0 = ty - floor(r)
  local circle = b.type == BrushType.CIRCLE and size > 2
  for dy = 0, size - 1 do
    for dx = 0, size - 1 do
      if not circle or ((dx - r) ^ 2 + (dy - r) ^ 2 <= (r + 0.35) ^ 2) then
        fn(x0 + dx, y0 + dy)
      end
    end
  end
end

-- A stroke collects texels per layer: each object paints on its own layer.
-- stroke = { erase, preview, byLayer = { [layer] = texels }, order, layerOf }
local function strokeTarget(stroke, oi)
  local layer = stroke.layerOf[oi]
  if layer == nil then
    layer = paintLayer(E.model.objects[oi]) or false
    stroke.layerOf[oi] = layer
  end
  if not layer then stroke.cur = nil; return end
  local set = stroke.byLayer[layer]
  if not set then
    set = {}
    stroke.byLayer[layer] = set
    stroke.order[#stroke.order + 1] = layer
  end
  stroke.cur = set
end

local function strokeDab(stroke, tx, ty)
  local set = stroke.cur
  if not set then return end
  local tw, th, tex = E.tw, E.th, E.tex
  brushTexels(tx, ty, function(x, y)
    if x >= 0 and y >= 0 and x < tw and y < th then
      local key = y * tw + x
      set[key] = true
      tex[key + 1] = stroke.preview
    end
  end)
end

local function strokeLine(stroke, x0, y0, x1, y1)
  local dx, dy = abs(x1 - x0), abs(y1 - y0)
  local n = max(dx, dy)
  for i = 0, n do
    local t = n == 0 and 0 or i / n
    strokeDab(stroke, floor(x0 + (x1 - x0) * t + 0.5), floor(y0 + (y1 - y0) * t + 0.5))
  end
end

-- Writes texels (set of keys y*tw+x) with value into the active layer's cel
local function writeTexels(layer, texels, value)
  local spr = E.sprite
  local frame = spr.frames[clamp(E.frameNo, 1, #spr.frames)]
  local cel = layer:cel(frame)
  local img
  if cel then
    img = Image(spr.spec)
    if layer.isBackground then img:drawImage(cel.image, cel.position)
    else img:drawImage(cel.image, cel.position) end
  else
    img = Image(spr.spec)
  end
  local tw = E.tw
  for key in pairs(texels) do
    img:drawPixel(key % tw, key // tw, value)
  end
  if cel then
    cel.image = img
    cel.position = Point(0, 0)
  else
    spr:newCel(layer, frame, img, Point(0, 0))
  end
end

local function commitStroke(stroke)
  local any = false
  for _, layer in ipairs(stroke.order) do if next(stroke.byLayer[layer]) then any = true end end
  if not any then return end
  commit(stroke.erase and "3D Erase" or "3D Paint", function()
    for _, layer in ipairs(stroke.order) do
      local set = stroke.byLayer[layer]
      if next(set) then writeTexels(layer, set, paintValue(stroke.erase, layer)) end
    end
  end)
end

-- Texel centers inside a face's UV polygon
local function faceTexels(f, fn)
  local uv = f.uv
  local n = #uv
  local x0, y0, x1, y1 = huge, huge, -huge, -huge
  for _, p in ipairs(uv) do
    x0, y0, x1, y1 = min(x0, p[1]), min(y0, p[2]), max(x1, p[1]), max(y1, p[2])
  end
  for ty = max(0, floor(y0)), min(E.th - 1, ceil(y1)) do
    for tx = max(0, floor(x0)), min(E.tw - 1, ceil(x1)) do
      local px, py = tx + 0.5, ty + 0.5
      local inside, sign = true, 0
      for j = 1, n do
        local a, b = uv[j], uv[j % n + 1]
        local cr = (b[1] - a[1]) * (py - a[2]) - (b[2] - a[2]) * (px - a[1])
        if cr ~= 0 then
          local s = cr > 0 and 1 or -1
          if sign == 0 then sign = s elseif s ~= sign then inside = false; break end
        end
      end
      if inside then fn(tx, ty) end
    end
  end
end

local function bucketFill(hit)
  local o = E.model.objects[hit.oi]
  local layer = paintLayer(o)
  if not layer then return end
  local tw = E.tw
  local texels = {}
  local tx, ty = clamp(floor(hit.u), 0, E.tw - 1), clamp(floor(hit.v), 0, E.th - 1)
  local target = E.tex[ty * tw + tx + 1]
  local faces = {}
  if E.mode == "edit" and hit.oi == E.active and anySelected(selectedFaces()) then
    for fi in pairs(selectedFaces()) do faces[#faces + 1] = o.faces[fi] end
    for _, f in ipairs(faces) do
      faceTexels(f, function(x, y)
        if E.tex[y * tw + x + 1] == target then texels[y * tw + x] = true end
      end)
    end
  else
    faceTexels(o.faces[hit.fi], function(x, y) texels[y * tw + x] = true end)
  end
  local value = paintValue(false, layer)
  commit("3D Fill", function() writeTexels(layer, texels, value) end)
end

local function pickColorAt(hit)
  local tx, ty = clamp(floor(hit.u), 0, E.tw - 1), clamp(floor(hit.v), 0, E.th - 1)
  local c = E.tex[ty * E.tw + tx + 1]
  if c and pc.rgbaA(c) > 0 then
    app.fgColor = Color { r = pc.rgbaR(c), g = pc.rgbaG(c), b = pc.rgbaB(c), a = pc.rgbaA(c) }
  end
end

----------------------------------------------------------------------
-- Unwrap: new pixel-perfect UVs; painted pixels move with their faces
----------------------------------------------------------------------
local function remapImage(oldImg, ox, oy, pairsList, W, H, keepOld)
  local newImg = Image(W, H, oldImg.colorMode)
  if keepOld then newImg:drawImage(oldImg, Point(ox, oy)) end
  local ow, oh = oldImg.width, oldImg.height
  for _, pr in ipairs(pairsList) do
    local old, new = pr.old, pr.new
    for j = 2, #new - 1 do
      local A, B, Cc = new[1], new[j], new[j + 1]
      local a, b, c = old[1], old[j], old[j + 1]
      local det = (B[1] - A[1]) * (Cc[2] - A[2]) - (Cc[1] - A[1]) * (B[2] - A[2])
      if abs(det) > 1e-12 then
        local x0 = max(0, floor(min(A[1], B[1], Cc[1])))
        local x1 = min(W - 1, ceil(max(A[1], B[1], Cc[1])))
        local y0 = max(0, floor(min(A[2], B[2], Cc[2])))
        local y1 = min(H - 1, ceil(max(A[2], B[2], Cc[2])))
        for y = y0, y1 do
          for x = x0, x1 do
            local px, py = x + 0.5, y + 0.5
            local l1 = ((px - A[1]) * (Cc[2] - A[2]) - (Cc[1] - A[1]) * (py - A[2])) / det
            local l2 = ((B[1] - A[1]) * (py - A[2]) - (px - A[1]) * (B[2] - A[2])) / det
            local l0 = 1 - l1 - l2
            if l0 >= -1e-6 and l1 >= -1e-6 and l2 >= -1e-6 then
              local su = floor(l0 * a[1] + l1 * b[1] + l2 * c[1]) - ox
              local sv = floor(l0 * a[2] + l1 * b[2] + l2 * c[2]) - oy
              if su >= 0 and sv >= 0 and su < ow and sv < oh then
                newImg:drawPixel(x, y, oldImg:getPixel(su, sv))
              end
            end
          end
        end
      end
    end
  end
  return newImg
end

-- Unwraps the whole model, growing the canvas when needed (inside commit)
local function unwrapModel(gap, spr, model)
  spr, model = spr or E.sprite, model or E.model
  local result, W, H = core.unwrap(model, gap, spr.width)
  W, H = max(W, spr.width), max(H, spr.height)
  local pairsList = {}
  for _, r in ipairs(result) do
    local old = {}
    for j, uv in ipairs(r.face.uv) do old[j] = { uv[1], uv[2] } end
    pairsList[#pairsList + 1] = { old = old, new = r.uv }
  end
  if W ~= spr.width then spr.width = W end
  if H ~= spr.height then spr.height = H end
  for _, cel in ipairs(spr.cels) do
    local layer = cel.layer
    if layer.isImage and not layer.isTilemap then
      local img = remapImage(cel.image, cel.position.x, cel.position.y, pairsList, W, H, layer.isBackground)
      cel.image = img
      cel.position = Point(0, 0)
    end
  end
  for _, r in ipairs(result) do r.face.uv = r.uv end
end

----------------------------------------------------------------------
-- Modal operators: grab / rotate / scale / inset
-- The mouse sets the amount; typing a number sets it exactly. X/Y/Z lock
-- to an axis, Shift+X/Y/Z to the plane without that axis. With
-- proportional editing (O) nearby vertices follow with a smooth falloff
-- (wheel = falloff size).
----------------------------------------------------------------------
local AXES = { X = { 1, 0, 0 }, Y = { 0, 1, 0 }, Z = { 0, 0, 1 } }

local function snapshot()
  return core.copyModel(E.model)
end

-- X-ray: set by the user, and always on in wireframe shading
local function xray() return E.xray or E.shadingMode == "wire" end

local function pickOpts(only)
  return { cull = not xray(), only = only, hiddenObjs = E.hidO, hiddenFaces = E.hidF }
end

-- Vertices of o that belong to a face that isn't hidden
local function visibleVerts(o)
  local s = {}
  if not next(E.hidF) then
    for vi = 1, #o.verts do s[vi] = true end
    return s
  end
  for _, f in ipairs(o.faces) do
    if not E.hidF[f] then for _, vi in ipairs(f.v) do s[vi] = true end end
  end
  return s
end

local function falloff(d, r)
  if d >= r then return 0 end
  local f = 1 - d / r
  return f * f * (3 - 2 * f)
end

-- Unselected vertices of o with their distance to the selection
local function propTargets(o, sel)
  local selList, list = {}, {}
  for vi in pairs(sel) do selList[#selList + 1] = o.verts[vi] end
  for vi, v in ipairs(o.verts) do
    if not sel[vi] then
      local best = huge
      for _, s in ipairs(selList) do
        local d = (v[1] - s[1]) ^ 2 + (v[2] - s[2]) ^ 2 + (v[3] - s[3]) ^ 2
        if d < best then best = d end
      end
      list[#list + 1] = { o, vi, { v[1], v[2], v[3] }, sqrt(best) }
    end
  end
  return list
end

local function beginModal(M)
  local sx, sy = view.project(E.V, M.px, M.py, M.pz)
  M.psx, M.psy = sx or E.mx, sy or E.my
  M.mx0, M.my0 = E.mx, E.my
  M.num, M.info = "", ""
  M.restore = M.restore or snapshot()
  M.label = M.label or M.kind
  E.modal = M
end

local function startModal(kind, opts)
  if not canEdit() then return end
  opts = opts or {}
  local targets = transformTargets()
  if #targets == 0 then
    if opts.restore then E.model = opts.restore end
    say("Nothing selected")
    return
  end
  local px, py, pz = 0, 0, 0
  local orig = {}
  for i, t in ipairs(targets) do
    local v = t[1].verts[t[2]]
    orig[i] = { v[1], v[2], v[3] }
    px, py, pz = px + v[1], py + v[2], pz + v[3]
  end
  local n = #targets
  local M = { kind = kind, targets = targets, orig = orig, px = px / n, py = py / n, pz = pz / n,
              axisName = opts.axisName, axis = opts.axis, restore = opts.restore, label = opts.label,
              onCommit = opts.onCommit }
  if E.prop and E.mode == "edit" and not opts.noProp then
    M.prop = propTargets(activeObj(), selectedVerts())
  end
  beginModal(M)
end

local function snapOn(ev)
  local s = E.snap
  if ev and ev.ctrlKey then s = not s end
  return s
end

local function rotateAround(x, y, z, ax, ay, az, ang)
  -- Rodrigues
  local c, s = cos(ang), sin(ang)
  local d = ax * x + ay * y + az * z
  local cx, cy, cz = ay * z - az * y, az * x - ax * z, ax * y - ay * x
  return x * c + cx * s + ax * d * (1 - c), y * c + cy * s + ay * d * (1 - c), z * c + cz * s + az * d * (1 - c)
end

local function constraintText(M)
  if M.axisName == "normal" then return "  along normal" end
  if M.axisName then return "  along " .. M.axisName end
  if M.planeName then
    local other = ({ X = "YZ", Y = "XZ", Z = "XY" })[M.planeName]
    return "  in " .. other .. " plane"
  end
  return ""
end

local function updateModal(mx, my, ev)
  local M = E.modal
  local V = E.V
  local snap = snapOn(ev)
  local g = E.grid
  local dxs, dys = mx - M.mx0, my - M.my0
  local num = (M.num ~= "") and tonumber(M.num) or nil
  local typed = (M.num ~= "") and ("[" .. M.num .. "]  ") or ""
  if M.kind == "inset" then
    local d0 = sqrt((M.mx0 - M.psx) ^ 2 + (M.my0 - M.psy) ^ 2)
    local d1 = sqrt((mx - M.psx) ^ 2 + (my - M.psy) ^ 2)
    local k = view.ppuAt(V, M.px, M.py, M.pz)
    -- towards the faces' center = thicker (away, when starting on the center)
    local t = (d0 >= 30) and (d0 - d1) / k or (d1 - d0) / k
    if snap then t = floor(t / g + 0.5) * g end
    if num then t = num end
    M.amount = M.rig.apply(t)
    M.info = typed .. string.format("thickness %.2f", M.amount)
    markDirty()
    return
  end
  local ax, pl = M.axis, M.plane
  local xf
  if M.kind == "grab" then
    local wx, wy, wz
    if num then
      local a = ax or ((M.planeName == "X") and AXES.Y or AXES.X)
      wx, wy, wz = a[1] * num, a[2] * num, a[3] * num
      M.info = typed .. string.format("D %.2f", num)
    elseif ax then
      local s0x, s0y = view.project(V, M.px, M.py, M.pz)
      local s1x, s1y = view.project(V, M.px + ax[1], M.py + ax[2], M.pz + ax[3])
      local t = 0
      if s0x and s1x then
        local ex, ey = s1x - s0x, s1y - s0y
        local l = ex * ex + ey * ey
        if l > 1e-6 then t = (dxs * ex + dys * ey) / l end
      end
      if snap then t = floor(t / g + 0.5) * g end
      wx, wy, wz = ax[1] * t, ax[2] * t, ax[3] * t
      M.info = string.format("D %.2f", t)
    else
      local k = view.ppuAt(V, M.px, M.py, M.pz)
      wx = (V.rx * dxs - V.ux * dys) / k
      wy = (V.ry * dxs - V.uy * dys) / k
      wz = (V.rz * dxs - V.uz * dys) / k
      if pl then
        local d = wx * pl[1] + wy * pl[2] + wz * pl[3]
        wx, wy, wz = wx - pl[1] * d, wy - pl[2] * d, wz - pl[3] * d
      end
      if snap then
        wx, wy, wz = floor(wx / g + 0.5) * g, floor(wy / g + 0.5) * g, floor(wz / g + 0.5) * g
      end
      M.info = string.format("D %.2f %.2f %.2f", wx, wy, wz)
    end
    xf = function(x, y, z) return x + wx, y + wy, z + wz end
  elseif M.kind == "rotate" then
    local rx, ry, rz
    if ax then rx, ry, rz = ax[1], ax[2], ax[3] else rx, ry, rz = V.fx, V.fy, V.fz end
    local a
    if num then
      a = rad(num)
      M.info = typed .. string.format("%.1f deg", num)
    else
      local a0 = atan(M.my0 - M.psy, M.mx0 - M.psx)
      local a1 = atan(my - M.psy, mx - M.psx)
      local ang = a1 - a0
      if snap then ang = rad(floor(deg(ang) / 15 + 0.5) * 15) end
      local facing = rx * V.fx + ry * V.fy + rz * V.fz
      a = (facing >= 0) and ang or -ang
      M.info = string.format("%.0f deg", deg(ang))
    end
    xf = function(x, y, z)
      local x2, y2, z2 = rotateAround(x - M.px, y - M.py, z - M.pz, rx, ry, rz, a)
      return M.px + x2, M.py + y2, M.pz + z2
    end
  else -- scale
    local s
    if num then
      s = num
      M.info = typed .. string.format("x%.3f", s)
    else
      local d0 = sqrt((M.mx0 - M.psx) ^ 2 + (M.my0 - M.psy) ^ 2)
      local d1 = sqrt((mx - M.psx) ^ 2 + (my - M.psy) ^ 2)
      s = d1 / max(d0, 4)
      if snap then s = floor(s * 10 + 0.5) / 10 end
      M.info = string.format("x%.2f", s)
    end
    xf = function(x, y, z)
      local dx, dy, dz = x - M.px, y - M.py, z - M.pz
      if ax then
        local d = (dx * ax[1] + dy * ax[2] + dz * ax[3]) * (s - 1)
        return x + ax[1] * d, y + ax[2] * d, z + ax[3] * d
      elseif pl then
        local d = dx * pl[1] + dy * pl[2] + dz * pl[3]
        return M.px + (dx - pl[1] * d) * s + pl[1] * d, M.py + (dy - pl[2] * d) * s + pl[2] * d,
               M.pz + (dz - pl[3] * d) * s + pl[3] * d
      end
      return M.px + dx * s, M.py + dy * s, M.pz + dz * s
    end
  end
  for i, t in ipairs(M.targets) do
    local v, o = t[1].verts[t[2]], M.orig[i]
    v[1], v[2], v[3] = xf(o[1], o[2], o[3])
  end
  if M.prop then
    local r = E.propR
    for _, p in ipairs(M.prop) do
      local v, o = p[1].verts[p[2]], p[3]
      local w = falloff(p[4], r)
      if w > 0 then
        local x, y, z = xf(o[1], o[2], o[3])
        v[1], v[2], v[3] = o[1] + (x - o[1]) * w, o[2] + (y - o[2]) * w, o[3] + (z - o[3]) * w
      else
        v[1], v[2], v[3] = o[1], o[2], o[3]
      end
    end
  end
  markDirty()
end

local function confirmModal()
  local M = E.modal
  E.modal = nil
  if M.kind == "inset" and (M.amount or 0) <= 0 then
    E.model = M.restore
    clearSel()
    say("Inset cancelled (no thickness)")
    markDirty()
    return
  end
  commit("3D " .. M.label, M.onCommit)
end

local function cancelModal()
  local M = E.modal
  E.modal = nil
  E.model = M.restore
  if M.label == "Extrude" or M.label == "Duplicate" or M.label == "Inset" then
    clearSel()
    if E.active > #E.model.objects then E.active = 1 end
    if E.mode == "object" then E.selObjs = { [E.active] = true } end
  end
  markDirty()
end

local function resetModalVerts(M)
  for i, t in ipairs(M.targets) do
    local v, o = t[1].verts[t[2]], M.orig[i]
    v[1], v[2], v[3] = o[1], o[2], o[3]
  end
  for _, p in ipairs(M.prop or {}) do
    local v, o = p[1].verts[p[2]], p[3]
    v[1], v[2], v[3] = o[1], o[2], o[3]
  end
end

-- X/Y/Z: lock to the axis; with plane = true (Shift) to the plane without it
local function setModalAxis(name, plane)
  local M = E.modal
  if M.kind == "inset" then return end
  if plane and M.kind ~= "rotate" then
    if M.planeName == name then M.planeName, M.plane = nil, nil
    else M.planeName, M.plane = name, AXES[name] end
    M.axisName, M.axis = nil, nil
  else
    if M.axisName == name then M.axisName, M.axis = nil, nil
    else M.axisName, M.axis = name, AXES[name] end
    M.planeName, M.plane = nil, nil
  end
  resetModalVerts(M)
  updateModal(E.mx, E.my)
end

local DIGITS = {}
for i = 0, 9 do DIGITS["Digit" .. i] = tostring(i); DIGITS["Numpad" .. i] = tostring(i) end

-- Typing a value while a modal tool runs; returns true when the key was used
local function modalNumKey(code)
  local M = E.modal
  local ch = DIGITS[code]
  if not ch then
    if code == "Period" or code == "NumpadDecimal" then ch = "."
    elseif code == "Minus" or code == "NumpadSubtract" then
      if M.num:sub(1, 1) == "-" then M.num = M.num:sub(2) else M.num = "-" .. M.num end
      return true
    elseif code == "Backspace" then
      M.num = M.num:sub(1, -2)
      return true
    else
      return false
    end
  end
  if ch == "." and M.num:find(".", 1, true) then return true end
  M.num = M.num .. ch
  return true
end

----------------------------------------------------------------------
-- Operations
----------------------------------------------------------------------
local function opExtrude()
  if E.mode ~= "edit" then say("Extrude works in Edit Mode (Tab)"); return end
  if not canEdit() then return end
  local fs = selectedFaces()
  if not anySelected(fs) then say("Select faces to extrude"); return end
  local restore = snapshot()
  local o = activeObj()
  local moved, nx, ny, nz = core.extrudeFaces(o, fs)
  -- keep the same faces selected; they now use the moved vertices
  if E.selMode ~= "face" then E.selV = moved end
  startModal("grab", { axis = { nx, ny, nz }, axisName = "normal", restore = restore, label = "Extrude", noProp = true })
  markDirty()
end

local function opDuplicate(thenGrab)
  if not canEdit() then return end
  local restore = snapshot()
  local onCommit
  if E.mode == "edit" then
    local fs = selectedFaces()
    if not anySelected(fs) then say("Select faces to duplicate"); return end
    local newF, newV = core.duplicateFaces(activeObj(), fs)
    E.selF, E.selV = newF, newV
  else
    local sel, dupPairs = {}, {}
    for _, oi in ipairs(core.sortedKeys(E.selObjs)) do
      local orig = E.model.objects[oi]
      local c = core.copyObject(orig)
      E.model.objects[#E.model.objects + 1] = c
      sel[#E.model.objects] = true
      E.active = #E.model.objects
      dupPairs[#dupPairs + 1] = { orig, c }
    end
    if not next(sel) then say("Select an object to duplicate"); return end
    E.selObjs = sel
    -- on commit: each copy gets its own layer (and texture space)
    onCommit = function() TL.duplicate(E.sprite, E.model, dupPairs, E.gap) end
  end
  markDirty()
  if thenGrab then startModal("grab", { restore = restore, label = "Duplicate", noProp = true, onCommit = onCommit })
  else commit("3D Duplicate", onCommit) end
end

local function opDelete()
  if not canEdit() then return end
  if E.mode == "edit" then
    local o = activeObj()
    local fs = E.selMode == "face" and E.selF or core.facesUsingVerts(o, E.selV, false)
    if not anySelected(fs) then return end
    commit("3D Delete", function() core.deleteFaces(o, fs) end)
    clearSel()
  else
    if not anySelected(E.selObjs) then return end
    commit("3D Delete", function()
      local keep, gone = {}, {}
      for i, o in ipairs(E.model.objects) do
        if not E.selObjs[i] then keep[#keep + 1] = o else gone[#gone + 1] = o.layer end
      end
      E.model.objects = keep
      TL.dropUnused(E.sprite, E.model, gone) -- their texture layers go too
    end)
    E.selObjs, E.active = {}, 1
  end
end

local function opFlip()
  if E.mode == "edit" then
    local fs = selectedFaces()
    if not anySelected(fs) then return end
    commit("3D Flip Normals", function() core.flipFaces(activeObj(), fs) end)
  else
    commit("3D Flip Normals", function()
      for oi in pairs(E.selObjs) do
        local o = E.model.objects[oi]
        local all = {}
        for fi = 1, #o.faces do all[fi] = true end
        core.flipFaces(o, all)
      end
    end)
  end
end

local function opSeparateJoin(forceJoin)
  if E.mode == "edit" and not forceJoin then
    local fs = selectedFaces()
    if not anySelected(fs) then say("Select faces to separate"); return end
    commit("3D Separate", function()
      local ni = core.separate(E.model, E.active, fs)
      TL.separate(E.sprite, E.model, activeObj(), E.model.objects[ni])
      clearSel()
      say("Separated into a new object")
      E.newObject = ni
    end)
  else
    local list = {}
    for oi in pairs(E.selObjs) do list[#list + 1] = oi end
    if #list < 2 then say("Select two or more objects to join"); return end
    commit("3D Join", function()
      local info = TL.beforeJoin(E.sprite, E.model, E.active, list)
      E.active = core.join(E.model, E.active, list)
      TL.afterJoin(E.sprite, E.model, E.model.objects[E.active], info)
      E.selObjs = { [E.active] = true }
    end)
  end
end

local function opUnwrap()
  if not canEdit() then return end
  local gap = max(0, floor(E.gap or 2))
  commit("3D Unwrap", function() unwrapModel(gap) end)
  say("Unwrapped: pixel-perfect islands, " .. gap .. " px gap")
end

local function opSelectAll()
  if E.mode == "edit" then
    local o = activeObj()
    if not o then return end
    local sel = E.selMode == "face" and E.selF or E.selV
    if anySelected(sel) then clearSel()
    elseif E.selMode == "face" then
      for fi, f in ipairs(o.faces) do if not E.hidF[f] then E.selF[fi] = true end end
    else
      for vi in pairs(visibleVerts(o)) do E.selV[vi] = true end
    end
  else
    if anySelected(E.selObjs) then E.selObjs = {}
    else
      for oi, ob in ipairs(E.model.objects) do if not E.hidO[ob] then E.selObjs[oi] = true end end
    end
  end
end

local function opSelectLinked(mx, my)
  if E.mode ~= "edit" then return end
  local o = activeObj()
  if not o then return end
  local start
  if mx then
    local hit = view.pickFace(E.model, E.V, mx, my, pickOpts(E.active))
    if hit then start = hit.fi end
  end
  if not start then
    local fs = selectedFaces()
    start = next(fs)
  end
  if not start then return end
  local linked = core.linkedFaces(o, start)
  if E.selMode == "face" then for fi in pairs(linked) do E.selF[fi] = true end
  else for vi in pairs(core.vertsOfFaces(o, linked)) do E.selV[vi] = true end end
end

local function opLoopCut()
  if E.mode ~= "edit" then say("Loop cut works in Edit Mode (Tab)"); return end
  if not canEdit() then return end
  E.loopcut = { count = 1 }
  say("Loop cut: hover an edge, wheel = number of cuts, click to cut")
end

local function applyLoopCut()
  local L = E.loopcut
  E.loopcut = nil
  if not L or not L.edge then return end
  commit("3D Loop Cut", function() core.loopCut(activeObj(), L.edge.fi, L.edge.j, L.count) end)
  clearSel()
end

local function needEdit(what)
  if E.mode ~= "edit" then say(what .. " works in Edit Mode (Tab)"); return false end
  return canEdit()
end

local function countOf(set)
  local n = 0
  for _ in pairs(set) do n = n + 1 end
  return n
end

local function opInset()
  if not needEdit("Inset") then return end
  local fs = selectedFaces()
  if not anySelected(fs) then say("Select faces to inset"); return end
  local restore = snapshot()
  local o = activeObj()
  local px, py, pz, n = 0, 0, 0, 0
  for fi in pairs(fs) do
    local cx, cy, cz = core.faceCenter(o, o.faces[fi])
    px, py, pz, n = px + cx, py + cy, pz + cz, n + 1
  end
  local rig = core.insetFaces(o, fs)
  if rig.maxT <= 0 then E.model = restore; say("These faces are too small to inset"); return end
  -- the selected faces are now the inner ones
  if E.selMode ~= "face" then E.selV = {}; for vi in pairs(rig.inner) do E.selV[vi] = true end end
  beginModal { kind = "inset", rig = rig, px = px / n, py = py / n, pz = pz / n, restore = restore, label = "Inset" }
  markDirty()
end

local function opSubdivide()
  if not needEdit("Subdivide") then return end
  local fs = selectedFaces()
  if not anySelected(fs) then say("Select faces to subdivide"); return end
  local o, newF = activeObj(), nil
  if commit("3D Subdivide", function() newF = core.subdivideFaces(o, fs) end) then
    if E.selMode == "face" then E.selF = newF else E.selV = core.vertsOfFaces(o, newF) end
  end
end

local function opMerge()
  if not needEdit("Merge") then return end
  local vs = selectedVerts()
  local n = countOf(vs)
  if n < 2 then say("Select 2 or more vertices to merge"); return end
  local keep
  commit("3D Merge", function() keep = core.mergeVerts(activeObj(), vs) end)
  clearSel()
  if keep and E.selMode ~= "face" then E.selV[keep] = true end
  say("Merged " .. n .. " vertices at their center")
end

local function opFill()
  if not needEdit("Fill") then return end
  local vs = selectedVerts()
  local o = activeObj()
  local fi
  local gap = max(0, floor(E.gap or 2))
  local ok = commit("3D Fill Face", function()
    local err
    fi, err = core.makeFace(o, vs)
    if not fi then error(err, 0) end
    unwrapModel(gap) -- the new face needs texture space; painted pixels move with their faces
  end)
  if ok and fi then
    if E.selMode == "face" then E.selF = { [fi] = true } end
    say("New face made; the model was unwrapped to give it texture space")
  end
end

-- Mirrors the selection across its own center along X, Y or Z
local function opMirror(name)
  if not canEdit() then return end
  local axis = ({ X = 1, Y = 2, Z = 3 })[name]
  if not axis then return end
  if E.mode == "edit" then
    local o = activeObj()
    local vs = selectedVerts()
    if not o or not anySelected(vs) then say("Nothing selected"); return end
    local c, n = 0, 0
    for vi in pairs(vs) do c, n = c + o.verts[vi][axis], n + 1 end
    commit("3D Mirror " .. name, function() core.mirrorVerts(o, vs, axis, c / n) end)
  else
    if not anySelected(E.selObjs) then say("Select objects to mirror"); return end
    local x0, y0, z0, x1, y1, z1 = core.bounds(E.model, E.selObjs)
    if not x0 then return end
    local c = ({ (x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2 })[axis]
    commit("3D Mirror " .. name, function()
      for oi in pairs(E.selObjs) do
        local o = E.model.objects[oi]
        local all = {}
        for vi = 1, #o.verts do all[vi] = true end
        core.mirrorVerts(o, all, axis, c)
      end
    end)
  end
  say("Mirrored along " .. name)
end

-- H hides the selection, Shift+H everything else; Alt+H reveals (view only)
local function opHide(unselected)
  if E.mode == "edit" then
    local o = activeObj()
    if not o then return end
    local fs = E.selMode == "face" and E.selF or core.facesUsingVerts(o, E.selV, false)
    local n = 0
    for fi, f in ipairs(o.faces) do
      if (fs[fi] == true) ~= (unselected == true) and not E.hidF[f] then E.hidF[f] = true; n = n + 1 end
    end
    clearSel()
    say(n .. " face(s) hidden  (Alt+H shows them)")
  else
    local n = 0
    for oi, o in ipairs(E.model.objects) do
      if (E.selObjs[oi] == true) ~= (unselected == true) and not E.hidO[o] then E.hidO[o] = true; n = n + 1 end
    end
    E.selObjs = {}
    say(n .. " object(s) hidden  (Alt+H shows them)")
  end
  markDirty()
end

local function opReveal()
  local n = countOf(E.hidO) + countOf(E.hidF)
  E.hidO, E.hidF = {}, {}
  if n > 0 then say("Showing everything") end
  markDirty()
end

-- LoopTools (like Blender's add-on): bridge, circle, curve, flatten, relax, space
local LT_DONE = {
  bridge = "Bridged: %d new faces (the model was unwrapped for them)",
  circle = "Circle: %d loop(s)", curve = "Curve: %d loop(s)", flatten = "Flattened %d vertices",
  relax = "Relaxed %d loop(s)", space = "Spaced %d loop(s)",
}
local RELAX_STEPS = { 1, 3, 5, 10, 25 }

local function opLoopTool(name)
  if not needEdit("LoopTools") then return end
  local o = activeObj()
  local vs = selectedVerts()
  if not anySelected(vs) then say("LoopTools: select a loop of edges, or faces"); return end
  local res
  local gap = max(0, floor(E.gap or 2))
  local ok = commit("3D LoopTools " .. name:sub(1, 1):upper() .. name:sub(2), function()
    local err
    res, err = LT[name](o, vs, { iterations = E.relaxSteps or 1 })
    if not res then error(err, 0) end
    if name == "bridge" then unwrapModel(gap) end
  end)
  if ok then
    if name == "bridge" then clearSel() end -- vertex numbers changed
    say(string.format(LT_DONE[name], res))
  end
end

-- Every object without a texture layer of its own gets one (named after it),
-- and its painted pixels move there from the shared layers
local function opSplitLayers()
  if not canEdit() then return end
  local n = 0
  if commit("3D Layer per Shape", function() n = TL.split(E.sprite, E.model) end) then
    say(n > 0 and (n .. " shape(s) moved to layers of their own") or "Every shape already has its own layer")
  end
end

local function opSelectInvert()
  if E.mode == "edit" then
    local o = activeObj()
    if not o then return end
    local n = {}
    if E.selMode == "face" then
      for fi, f in ipairs(o.faces) do if not E.selF[fi] and not E.hidF[f] then n[fi] = true end end
      E.selF = n
    else
      for vi in pairs(visibleVerts(o)) do if not E.selV[vi] then n[vi] = true end end
      E.selV = n
    end
  else
    local n = {}
    for oi, o in ipairs(E.model.objects) do if not E.selObjs[oi] and not E.hidO[o] then n[oi] = true end end
    E.selObjs = n
  end
end

-- Grows (or shrinks) the edit-mode selection by one ring of faces
local function opSelectGrow(grow)
  if E.mode ~= "edit" then return end
  local o = activeObj()
  if not o then return end
  if E.selMode == "face" then
    if grow then
      local touch = core.facesUsingVerts(o, core.vertsOfFaces(o, E.selF), false)
      for fi in pairs(touch) do if not E.hidF[o.faces[fi]] then E.selF[fi] = true end end
    else
      local border = {}
      for fi, f in ipairs(o.faces) do
        if not E.selF[fi] then for _, vi in ipairs(f.v) do border[vi] = true end end
      end
      local n = {}
      for fi in pairs(E.selF) do
        local inner = true
        for _, vi in ipairs(o.faces[fi].v) do if border[vi] then inner = false; break end end
        if inner then n[fi] = true end
      end
      E.selF = n
    end
  else
    if grow then
      for fi in pairs(core.facesUsingVerts(o, E.selV, false)) do
        local f = o.faces[fi]
        if not E.hidF[f] then for _, vi in ipairs(f.v) do E.selV[vi] = true end end
      end
    else
      local drop = {}
      for _, f in ipairs(o.faces) do
        local partial = false
        for _, vi in ipairs(f.v) do if not E.selV[vi] then partial = true; break end end
        if partial then for _, vi in ipairs(f.v) do drop[vi] = true end end
      end
      local n = {}
      for vi in pairs(E.selV) do if not drop[vi] then n[vi] = true end end
      E.selV = n
    end
  end
end

local function addShape()
  if not canEdit() then return end
  local d = Dialog { title = "Add Shape" }
  d:combobox { id = "shape", label = "Shape", option = E.lastShape or "Cube",
               options = { "Cube", "Plane", "Cylinder", "Cone", "Pyramid", "Sphere" } }
  d:number { id = "sx", label = "X", text = "8", decimals = 0 }
  d:number { id = "sy", label = "Y", text = "8", decimals = 0 }
  d:number { id = "sz", label = "Z", text = "8", decimals = 0 }
  d:slider { id = "segs", label = "Segments", min = 3, max = 32, value = 8 }
  d:button { id = "ok", text = "Add", focus = true }
  d:button { id = "cancel", text = "Cancel" }
  d:show()
  local data = d.data
  if not data.ok then return end
  E.lastShape = data.shape
  local sx, sy, sz = max(1, data.sx), max(1, data.sy), max(1, data.sz)
  local c = E.cam
  local cx, cz = floor(c.tx + 0.5), floor(c.tz + 0.5)
  local o = core.primitive(data.shape, sx, sy, sz, data.segs, cx, cz)
  o.name = data.shape
  local gap = max(0, floor(E.gap or 2))
  commit("3D Add " .. data.shape, function()
    E.model.objects[#E.model.objects + 1] = o
    TL.giveNew(E.sprite, E.model, { o }) -- its texture goes on a layer named after it
    unwrapModel(gap)
  end)
  E.active = #E.model.objects
  E.selObjs = { [E.active] = true }
  clearSel()
  say(o.name .. " added on its own layer; the model was unwrapped")
end

----------------------------------------------------------------------
-- Selection by click / box
----------------------------------------------------------------------
local function distToSeg(px, py, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local l = dx * dx + dy * dy
  local t = 0
  if l > 0 then t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / l)) end
  local x, y = ax + dx * t, ay + dy * t
  return sqrt((px - x) ^ 2 + (py - y) ^ 2)
end

-- Nearest visible edge of o under the mouse: returns its two vertex indices
local function pickEdgeAt(o, mx, my)
  local V = E.V
  local best, bd
  local seen = {}
  for _, f in ipairs(o.faces) do
    if not E.hidF[f] then
      local n = #f.v
      for j = 1, n do
        local a, b = f.v[j], f.v[j % n + 1]
        local k = core.edgeKey(a, b)
        if not seen[k] then
          seen[k] = true
          local pa, pb = o.verts[a], o.verts[b]
          local x1, y1, x2, y2 = view.segment(V, pa[1], pa[2], pa[3], pb[1], pb[2], pb[3])
          if x1 then
            local d = distToSeg(mx, my, x1, y1, x2, y2)
            if d < 10 and (not bd or d < bd) and (xray() or view.visible(E.T, E.ps, V,
                (pa[1] + pb[1]) / 2, (pa[2] + pb[2]) / 2, (pa[3] + pb[3]) / 2)) then
              best, bd = { a, b }, d
            end
          end
        end
      end
    end
  end
  return best
end

local function clickSelect(mx, my, add)
  local V = E.V
  if E.mode == "object" then
    local hit = view.pickFace(E.model, V, mx, my, pickOpts())
    if not add then E.selObjs = {} end
    if hit then
      if add and E.selObjs[hit.oi] then E.selObjs[hit.oi] = nil
      else
        E.selObjs[hit.oi] = true
        E.active = hit.oi
        -- its texture layer becomes the active layer, for painting in 2D
        local l = TL.of(E.sprite, E.model.objects[hit.oi])
        if l and app.sprite == E.sprite then pcall(function() app.layer = l end) end
      end
    end
    return
  end
  local o = activeObj()
  if not o then return end
  if E.selMode == "vert" then
    local vis = visibleVerts(o)
    local best, bd
    for vi, v in ipairs(o.verts) do
      if vis[vi] then
        local sx, sy = view.project(V, v[1], v[2], v[3])
        if sx then
          local d = sqrt((sx - mx) ^ 2 + (sy - my) ^ 2)
          if d < 12 and (not bd or d < bd) and (xray() or view.visible(E.T, E.ps, V, v[1], v[2], v[3])) then
            best, bd = vi, d
          end
        end
      end
    end
    if not add then E.selV = {} end
    if best then
      if add and E.selV[best] then E.selV[best] = nil else E.selV[best] = true end
    end
  elseif E.selMode == "edge" then
    local e = pickEdgeAt(o, mx, my)
    if not add then E.selV = {} end
    if e then
      if add and E.selV[e[1]] and E.selV[e[2]] then E.selV[e[1]], E.selV[e[2]] = nil, nil
      else E.selV[e[1]], E.selV[e[2]] = true, true end
    end
  else
    local hit = view.pickFace(E.model, V, mx, my, pickOpts(E.active))
    if not add then E.selF = {} end
    if hit then
      if add and E.selF[hit.fi] then E.selF[hit.fi] = nil else E.selF[hit.fi] = true end
    end
  end
end

local function boxSelect(x0, y0, x1, y1, add)
  local V = E.V
  local lx, hx, ly, hy = min(x0, x1), max(x0, x1), min(y0, y1), max(y0, y1)
  local function inside(x, y, z)
    local sx, sy = view.project(V, x, y, z)
    return sx and sx >= lx and sx <= hx and sy >= ly and sy <= hy
  end
  if E.mode == "object" then
    if not add then E.selObjs = {} end
    for oi, o in ipairs(E.model.objects) do
      if not E.hidO[o] then
        for _, v in ipairs(o.verts) do
          if inside(v[1], v[2], v[3]) then E.selObjs[oi] = true; E.active = oi; break end
        end
      end
    end
    return
  end
  local o = activeObj()
  if not o then return end
  if E.selMode ~= "face" then
    if not add then E.selV = {} end
    local vis = visibleVerts(o)
    for vi, v in ipairs(o.verts) do
      if vis[vi] and inside(v[1], v[2], v[3]) and (xray() or view.visible(E.T, E.ps, V, v[1], v[2], v[3])) then
        E.selV[vi] = true
      end
    end
  else
    if not add then E.selF = {} end
    for fi, f in ipairs(o.faces) do
      if not E.hidF[f] then
        local cx, cy, cz = core.faceCenter(o, f)
        local nx, ny, nz = core.faceNormal(o, f)
        if inside(cx, cy, cz) and (xray() or (view.frontFacing(V, nx, ny, nz, cx, cy, cz)
            and view.visible(E.T, E.ps, V, cx + nx * 0.05, cy + ny * 0.05, cz + nz * 0.05))) then
          E.selF[fi] = true
        end
      end
    end
  end
end

----------------------------------------------------------------------
-- Drawing
--
-- Canvas layout (Blender-like): a side menu on the left or right; the 3D
-- viewport with a header bar on top (mode, select mode, shading, x-ray,
-- persp/ortho), a navigation gizmo in its top-right corner (click an axis
-- to view from it) and a status bar at the bottom (hints and statistics).
----------------------------------------------------------------------
local COL = {
  bg = Color { r = 44, g = 44, b = 52 },
  bar = Color { r = 30, g = 30, b = 36, a = 238 },
  barLine = Color { r = 0, g = 0, b = 0, a = 90 },
  grid = Color { r = 255, g = 255, b = 255, a = 28 },
  axisX = Color { r = 220, g = 70, b = 70, a = 170 },
  axisZ = Color { r = 70, g = 120, b = 230, a = 170 },
  edge = Color { r = 20, g = 20, b = 24, a = 200 },
  edgeHidden = Color { r = 20, g = 20, b = 24, a = 60 },
  wire = Color { r = 200, g = 200, b = 210, a = 200 },
  wireDim = Color { r = 200, g = 200, b = 210, a = 70 },
  sel = Color { r = 255, g = 150, b = 40 },
  active = Color { r = 255, g = 210, b = 90 },
  vert = Color { r = 15, g = 15, b = 18 },
  vertWire = Color { r = 230, g = 230, b = 240 },
  text = Color { r = 225, g = 225, b = 235 },
  dim = Color { r = 160, g = 160, b = 175 },
  warn = Color { r = 255, g = 200, b = 90 },
  toast = Color { r = 18, g = 18, b = 22, a = 205 },
  cut = Color { r = 255, g = 230, b = 60 },
  brush = Color { r = 255, g = 255, b = 255, a = 220 },
  box = Color { r = 255, g = 255, b = 255, a = 160 },
  prop = Color { r = 255, g = 255, b = 255, a = 110 },
  secBg = Color { r = 0, g = 0, b = 0, a = 38 },
  secHot = Color { r = 0, g = 0, b = 0, a = 70 },
  gizBg = Color { r = 255, g = 255, b = 255, a = 26 },
  gizLabel = Color { r = 20, g = 20, b = 24 },
}
local SOLID_TEX = { 0xffbcb5ae } -- solid shading: one light grey texel

local SB_W = 124   -- side menu width
local STAT_H = 18  -- status bar height

-- Defined further down (the menus call them)
local toggleMode, setSelMode
local Ops = {} -- window actions (dock/float/close), filled in at the end

local function line(gc, V, a, b)
  local x1, y1, x2, y2 = view.segment(V, a[1], a[2], a[3], b[1], b[2], b[3])
  if x1 then gc:moveTo(x1, y1); gc:lineTo(x2, y2) end
end

local function circle(gc, x, y, r, fill)
  local ok = pcall(function()
    gc:beginPath()
    gc:oval(Rectangle(floor(x - r + 0.5), floor(y - r + 0.5), floor(r * 2 + 0.5), floor(r * 2 + 0.5)))
    if fill then gc:fill() else gc:stroke() end
  end)
  if not ok and fill then gc:fillRect(Rectangle(floor(x - r), floor(y - r), floor(r * 2), floor(r * 2))) end
end

local function inRect(r, x, y) return x >= r.x and y >= r.y and x < r.x + r.width and y < r.y + r.height end

-- Cuts s so it fits in maxW pixels
local function fitText(gc, s, maxW)
  if maxW <= 0 then return "" end
  if gc:measureText(s).width <= maxW then return s end
  while #s > 0 and gc:measureText(s .. "..").width > maxW do s = s:sub(1, -2) end
  return s .. ".."
end

local function themeColors(gc)
  local theme = gc.theme
  local function tcolor(id, fallback)
    local ok, c = pcall(function() return theme.color[id] end)
    return (ok and c) or fallback
  end
  E.theme = E.theme or {
    face = tcolor("face", Color { r = 70, g = 70, b = 80 }),
    text = tcolor("button_normal_text", COL.text),
    textOn = tcolor("button_selected_text", COL.text),
  }
  return E.theme
end

local function drawButton(gc, r, label, on, hot)
  local part = on and "buttonset_item_pushed" or (hot and "buttonset_item_hot" or "buttonset_item_normal")
  if not pcall(function() gc:drawThemeRect(part, r) end) then
    gc.color = on and COL.sel or Color { r = 90, g = 90, b = 100 }
    gc:fillRect(r)
  end
  local th = E.theme
  local sz = gc:measureText(label)
  gc.color = on and th.textOn or th.text
  gc:fillText(fitText(gc, label, r.width - 4), r.x + max(2, floor((r.width - sz.width) / 2)),
              r.y + floor((r.height - sz.height) / 2))
end

-- Text in a dark box (status messages and the running tool)
local function toast(gc, x, y, text, color)
  local sz = gc:measureText(text)
  gc.color = COL.toast
  gc:fillRect(Rectangle(x, y, sz.width + 10, sz.height + 6))
  gc.color = color
  gc:fillText(text, x + 5, y + 3)
  return y + sz.height + 9
end

local function isHot(r)
  local m = E.uiMouse
  return m ~= nil and inRect(r, m[1], m[2])
end

local function drawFloor(gc, V)
  local c = E.cam
  local step = E.grid
  local span = c.dist * 1.6
  while span / step > 40 do step = step * 2 end
  local cx, cz = floor(c.tx / step) * step, floor(c.tz / step) * step
  local n = ceil(span / step)
  gc.strokeWidth = 1
  gc.color = COL.grid
  gc:beginPath()
  for i = -n, n do
    local x = cx + i * step
    if x ~= 0 then line(gc, V, { x, 0, cz - n * step }, { x, 0, cz + n * step }) end
    local z = cz + i * step
    if z ~= 0 then line(gc, V, { cx - n * step, 0, z }, { cx + n * step, 0, z }) end
  end
  gc:stroke()
  gc.color = COL.axisX
  gc:beginPath(); line(gc, V, { cx - n * step, 0, 0 }, { cx + n * step, 0, 0 }); gc:stroke()
  gc.color = COL.axisZ
  gc:beginPath(); line(gc, V, { 0, 0, cz - n * step }, { 0, 0, cz + n * step }); gc:stroke()
end

local function drawObjectEdges(gc, V, o, color, hiddenColor)
  local seen = {}
  local vis, hid = {}, {}
  local xr = xray()
  for _, f in ipairs(o.faces) do
    if not E.hidF[f] then
      local nx, ny, nz = core.faceNormal(o, f)
      local p0 = o.verts[f.v[1]]
      local front = view.frontFacing(V, nx, ny, nz, p0[1], p0[2], p0[3])
      local n = #f.v
      for j = 1, n do
        local a, b = f.v[j], f.v[j % n + 1]
        local k = core.edgeKey(a, b)
        if not seen[k] or (front and seen[k] == "h") then
          local pa, pb = o.verts[a], o.verts[b]
          local mxp, myp, mzp = (pa[1] + pb[1]) / 2, (pa[2] + pb[2]) / 2, (pa[3] + pb[3]) / 2
          local isVis = front and view.visible(E.T, E.ps, V, mxp + nx * 0.02, myp + ny * 0.02, mzp + nz * 0.02)
          if isVis or xr then vis[k] = { pa, pb }; hid[k] = nil; seen[k] = "v"
          elseif not seen[k] then hid[k] = { pa, pb }; seen[k] = "h" end
        end
      end
    end
  end
  if hiddenColor then
    gc.color = hiddenColor
    gc:beginPath()
    for _, e in pairs(hid) do line(gc, V, e[1], e[2]) end
    gc:stroke()
  end
  gc.color = color
  gc:beginPath()
  for _, e in pairs(vis) do line(gc, V, e[1], e[2]) end
  gc:stroke()
end

local function drawEditOverlay(gc, V)
  local o = activeObj()
  if not o then return end
  local wire = E.shadingMode == "wire"
  local xr = xray()
  -- (selected faces are tinted by the renderer, with proper depth)
  gc.strokeWidth = 1
  drawObjectEdges(gc, V, o, wire and COL.wire or COL.edge, (xr or wire) and nil or COL.edgeHidden)
  -- selected edges (both ends selected)
  local sv = selectedVerts()
  gc.color = COL.sel
  gc.strokeWidth = 2
  gc:beginPath()
  for _, f in ipairs(o.faces) do
    if not E.hidF[f] then
      local n = #f.v
      for j = 1, n do
        local a, b = f.v[j], f.v[j % n + 1]
        if sv[a] and sv[b] then line(gc, V, o.verts[a], o.verts[b]) end
      end
    end
  end
  gc:stroke()
  gc.strokeWidth = 1
  if E.selMode == "vert" then
    local visV = visibleVerts(o)
    for vi, v in ipairs(o.verts) do
      if visV[vi] and (xr or sv[vi] or view.visible(E.T, E.ps, V, v[1], v[2], v[3])) then
        local sx, sy = view.project(V, v[1], v[2], v[3])
        if sx then
          gc.color = sv[vi] and COL.sel or (wire and COL.vertWire or COL.vert)
          local r = sv[vi] and 2 or 1
          gc:fillRect(Rectangle(floor(sx) - r, floor(sy) - r, r * 2 + 1, r * 2 + 1))
        end
      end
    end
  elseif E.selMode == "face" then
    for fi, f in ipairs(o.faces) do
      if not E.hidF[f] then
        local cx, cy, cz = core.faceCenter(o, f)
        local nx, ny, nz = core.faceNormal(o, f)
        if E.selF[fi] or xr or (view.frontFacing(V, nx, ny, nz, cx, cy, cz)
            and view.visible(E.T, E.ps, V, cx + nx * 0.05, cy + ny * 0.05, cz + nz * 0.05)) then
          local sx, sy = view.project(V, cx, cy, cz)
          if sx then
            gc.color = E.selF[fi] and COL.sel or (wire and COL.vertWire or COL.vert)
            gc:fillRect(Rectangle(floor(sx) - 1, floor(sy) - 1, 3, 3))
          end
        end
      end
    end
  end
end

local function drawLoopCutPreview(gc, V)
  local L = E.loopcut
  if not L or not L.edge then return end
  local o = activeObj()
  local ring = core.edgeRing(o, L.edge.fi, L.edge.j)
  gc.color = COL.cut
  gc.strokeWidth = 2
  gc:beginPath()
  for _, e in ipairs(ring) do
    local f = o.faces[e.fi]
    local q = f.v
    local i1, i2, i3, i4 = e.j, e.j % 4 + 1, (e.j + 1) % 4 + 1, (e.j + 2) % 4 + 1
    for k = 1, L.count do
      local t = k / (L.count + 1)
      local a, b = o.verts[q[i1]], o.verts[q[i2]]
      local c, d = o.verts[q[i4]], o.verts[q[i3]]
      line(gc, V, { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t },
                  { c[1] + (d[1] - c[1]) * t, c[2] + (d[2] - c[2]) * t, c[3] + (d[3] - c[3]) * t })
    end
  end
  gc:stroke()
  gc.strokeWidth = 1
end

local function drawBrushPreview(gc, V)
  local h = E.hover
  if not h or not h.paint then return end
  local o = E.model.objects[h.oi]
  local f = o and o.faces[h.fi]
  if not f then return end
  local size = app.brush.size or 1
  if toolId() == "paint_bucket" or toolId() == "eyedropper" then size = 1 end
  local tx, ty = floor(h.u), floor(h.v)
  local x0 = tx - floor((size - 1) / 2)
  local y0 = ty - floor((size - 1) / 2)
  local corners = { { x0, y0 }, { x0 + size, y0 }, { x0 + size, y0 + size }, { x0, y0 + size } }
  gc.color = COL.brush
  gc:beginPath()
  local first = true
  for _, cpt in ipairs(corners) do
    local x, y, z = view.uvTo3D(o, f, h.tri, cpt[1], cpt[2])
    if not x then return end
    local nx, ny, nz = core.faceNormal(o, f)
    local sx, sy = view.project(V, x + nx * 0.01, y + ny * 0.01, z + nz * 0.01)
    if not sx then return end
    if first then gc:moveTo(sx, sy); first = false else gc:lineTo(sx, sy) end
  end
  gc:closePath()
  gc:stroke()
end

local function drawPropCircle(gc, V)
  local M = E.modal
  if not M or not M.prop then return end
  local sx, sy = view.project(V, M.px, M.py, M.pz)
  if not sx then return end
  local r = E.propR * view.ppuAt(V, M.px, M.py, M.pz)
  gc.color = COL.prop
  gc.antialias = true
  circle(gc, sx, sy, r, false)
  gc.antialias = false
end

----------------------------------------------------------------------
-- Navigation gizmo (top right of the viewport)
----------------------------------------------------------------------
local VIEW_ANGLES = { X = { 90, 0 }, ["-X"] = { -90, 0 }, Y = { 0, 90 }, ["-Y"] = { 0, -90 },
                      Z = { 0, 0 }, ["-Z"] = { 180, 0 } }

-- View from an axis side; clicking the side already in view flips to the opposite
local function viewFromAxis(axis, sgn)
  local a = AXES[axis]
  local V = E.V
  if V and -(V.fx * a[1] + V.fy * a[2] + V.fz * a[3]) * sgn > 0.99 then sgn = -sgn end
  local t = VIEW_ANGLES[(sgn < 0 and "-" or "") .. axis]
  setView(t[1], t[2])
end

local GIZ_AXES = {
  { "X", 1, 0, 0, Color { r = 235, g = 80, b = 80 } },
  { "Y", 0, 1, 0, Color { r = 120, g = 200, b = 80 } },
  { "Z", 0, 0, 1, Color { r = 80, g = 140, b = 255 } },
}

local function drawGizmo(gc, V, X, VW)
  local R, L = 36, 25
  local gx, gy = X + VW - R - 8, E.hdrH + R + 8
  E.giz = { x = gx, y = gy, r = R }
  local balls = {}
  for _, d in ipairs(GIZ_AXES) do
    for sgn = 1, -1, -2 do
      local x, y, z = d[2] * sgn, d[3] * sgn, d[4] * sgn
      balls[#balls + 1] = {
        axis = d[1], sgn = sgn, col = d[5],
        sx = gx + (x * V.rx + y * V.ry + z * V.rz) * L,
        sy = gy - (x * V.ux + y * V.uy + z * V.uz) * L,
        depth = -(x * V.fx + y * V.fy + z * V.fz),
      }
    end
  end
  table.sort(balls, function(a, b) return a.depth < b.depth end)
  gc.antialias = true
  if E.gizHot then gc.color = COL.gizBg; circle(gc, gx, gy, R, true) end
  gc.strokeWidth = 2
  for _, b in ipairs(balls) do
    if b.sgn > 0 then
      gc.color = b.col
      gc:beginPath(); gc:moveTo(gx, gy); gc:lineTo(b.sx, b.sy); gc:stroke()
    end
  end
  gc.strokeWidth = 1
  for _, b in ipairs(balls) do
    local r = Rectangle(floor(b.sx - 8), floor(b.sy - 8), 16, 16)
    local hot = isHot(r)
    if b.sgn > 0 then
      gc.color = hot and Color { r = 255, g = 255, b = 255 } or b.col
      circle(gc, b.sx, b.sy, 7, true)
      local t = gc:measureText(b.axis)
      gc.color = COL.gizLabel
      gc:fillText(b.axis, floor(b.sx - t.width / 2 + 0.5), floor(b.sy - t.height / 2 + 0.5))
    else
      gc.color = Color { r = b.col.red, g = b.col.green, b = b.col.blue, a = hot and 220 or 70 }
      circle(gc, b.sx, b.sy, 5.5, true)
      gc.color = b.col
      circle(gc, b.sx, b.sy, 5.5, false)
    end
    local name = (b.sgn < 0 and "-" or "+") .. b.axis
    E.hits[#E.hits + 1] = { rect = r, act = function() viewFromAxis(b.axis, b.sgn) end,
                            tip = "View from " .. name .. " (click again for the other side)  Drag around: orbit" }
  end
  gc.antialias = false
end

----------------------------------------------------------------------
-- Header bar (top of the viewport)
----------------------------------------------------------------------
local SHADING_NEXT = { texture = "solid", solid = "wire", wire = "texture" }

local function setShading(m)
  E.shadingMode = m
  markDirty()
end

local function headerGroups()
  local edit = E.mode == "edit"
  local sm = E.shadingMode
  local left = {
    { { "Object", not edit, function() if edit then toggleMode() end end, "Object Mode: whole objects (Tab)" },
      { "Edit", edit, function() if not edit then toggleMode() end end, "Edit Mode: vertices, edges, faces (Tab)" } },
  }
  if edit then
    left[2] = {
      { "Vert", E.selMode == "vert", function() setSelMode("vert") end, "Vertex select (1)" },
      { "Edge", E.selMode == "edge", function() setSelMode("edge") end, "Edge select (2)" },
      { "Face", E.selMode == "face", function() setSelMode("face") end, "Face select (3)" },
    }
  end
  local right = {
    { { "Wire", sm == "wire", function() setShading("wire") end, "Wireframe shading (Shift+Z; Z cycles)" },
      { "Solid", sm == "solid", function() setShading("solid") end, "Solid shading: shape without the texture (Z cycles)" },
      { "Tex", sm == "texture", function() setShading("texture") end, "Textured shading (Z cycles)" } },
    { { "X-ray", E.xray, function() E.xray = not E.xray end, "See and select through faces (Alt+Z)" } },
    { { E.cam.ortho and "Ortho" or "Persp", false, function() E.cam.ortho = not E.cam.ortho end,
        "Perspective / orthographic (5)" } },
  }
  return left, right
end

-- Lays out the header buttons; sets E.hdrHits and E.hdrH (one or two rows)
local function layoutHeader(gc, X, VW)
  local left, right = headerGroups()
  local function measure(groups)
    local w = 0
    for gi, g in ipairs(groups) do
      if gi > 1 then w = w + 6 end
      for _, b in ipairs(g) do
        b.w = gc:measureText(b[1]).width + 12
        w = w + b.w
      end
    end
    return w
  end
  local lw, rw = measure(left), measure(right)
  local hits = {}
  local function place(groups, x, y)
    for gi, g in ipairs(groups) do
      if gi > 1 then x = x + 6 end
      for _, b in ipairs(g) do
        hits[#hits + 1] = { rect = Rectangle(x, y, b.w, 16), label = b[1], on = b[2], act = b[3], tip = b[4] }
        x = x + b.w
      end
    end
  end
  place(left, X + 5, 3)
  if lw + rw + 22 <= VW then
    place(right, X + VW - 5 - rw, 3)
    E.hdrH = 22
  else
    place(right, X + max(5, VW - 5 - rw), 22)
    E.hdrH = 41
  end
  E.hdrHits = hits
end

local function drawHeader(gc, X, VW)
  gc.color = COL.bar
  gc:fillRect(Rectangle(X, 0, VW, E.hdrH))
  gc.color = COL.barLine
  gc:fillRect(Rectangle(X, E.hdrH, VW, 1))
  for _, h in ipairs(E.hdrHits or {}) do
    drawButton(gc, h.rect, h.label, h.on, isHot(h.rect))
    E.hits[#E.hits + 1] = h
  end
end

----------------------------------------------------------------------
-- Side menu (left or right of the viewport), in collapsible sections
----------------------------------------------------------------------
local function sidebarItems()
  local edit = E.mode == "edit"
  local items = {}
  local function add(it) items[#items + 1] = it end
  local function sec(name) add { kind = "section", text = name } end
  local function btn(text, act, tip, full) add { kind = "button", half = not full, text = text, act = act, tip = tip } end
  local function tog(text, get, set, tip, full) add { kind = "toggle", half = not full, text = text, on = get, act = set, tip = tip } end
  local function row(text, subs, tip, get) add { kind = "row", text = text, subs = subs, tip = tip, get = get } end
  local function stepper(text, get, dec, inc, tip) row(text, { { "-", dec }, { "+", inc } }, tip, get) end

  sec("Tools")
  if edit then
    btn("Extrude", opExtrude, "Extrude selected faces (E)")
    btn("Inset", opInset, "Inset selected faces (I), type a thickness")
    btn("Loop cut", opLoopCut, "Loop cut: hover an edge, wheel = cuts (Ctrl+R)")
    btn("Subdivide", opSubdivide, "Split selected faces into quads")
    btn("Merge", opMerge, "Merge selected vertices at their center (M)")
    btn("Fill", opFill, "Make a face from the selected vertices (F)")
    btn("Separate", function() opSeparateJoin(false) end, "Selected faces to a new object (P)")
  else
    btn("Add", addShape, "Add a shape (Shift+A)")
    btn("Join", function() opSeparateJoin(true) end, "Join selected objects (Ctrl+J)")
  end
  btn("Duplicate", function() opDuplicate(true) end, "Duplicate and move (Shift+D)")
  btn("Delete", opDelete, "Delete the selection (X)")
  btn("Flip", opFlip, "Flip normals (N)")

  sec("Transform")
  btn("Move", function() startModal("grab") end, "Grab (G), then X/Y/Z axis, Shift+X/Y/Z plane, or type a value")
  btn("Rotate", function() startModal("rotate") end, "Rotate (R), then X/Y/Z axis, or type degrees")
  btn("Scale", function() startModal("scale") end, "Scale (S), then X/Y/Z axis, or type a factor")
  tog("Snap", function() return E.snap end, function() E.snap = not E.snap end, "Snap to the grid (Ctrl inverts)")
  row("Mirror", { { "X", function() opMirror("X") end }, { "Y", function() opMirror("Y") end },
                  { "Z", function() opMirror("Z") end } }, "Mirror the selection (Ctrl+M, then X/Y/Z)")
  stepper("Grid", function() return E.grid end,
    function() E.grid = max(0.25, E.grid / 2) end, function() E.grid = min(64, E.grid * 2) end, "Snap grid (- / =)")
  if edit then
    tog("Proportional", function() return E.prop end, function() E.prop = not E.prop end,
        "Proportional editing (O): nearby vertices follow, wheel sets the reach", true)
    stepper("Reach", function() return E.propR end,
      function() E.propR = max(0.5, E.propR / 1.25) end, function() E.propR = min(512, E.propR * 1.25) end,
      "Proportional editing reach (wheel while moving)")
  end

  if edit then
    sec("LoopTools")
    btn("Bridge", function() opLoopTool("bridge") end, "Join two or more loops (or faces) with faces; 3+ loops loft")
    btn("Circle", function() opLoopTool("circle") end, "Make each selected loop a circle")
    btn("Curve", function() opLoopTool("curve") end, "Smooth each loop into an evenly spaced curve")
    btn("Flatten", function() opLoopTool("flatten") end, "Move the selection onto its best-fit plane")
    btn("Relax", function() opLoopTool("relax") end, "Smooth each loop, keeping its size")
    btn("Space", function() opLoopTool("space") end, "Even out the spacing along each loop")
    stepper("Relax steps", function() return E.relaxSteps or 1 end,
      function()
        local cur = E.relaxSteps or 1
        for i = #RELAX_STEPS, 1, -1 do if RELAX_STEPS[i] < cur then E.relaxSteps = RELAX_STEPS[i]; return end end
      end,
      function()
        local cur = E.relaxSteps or 1
        for _, v in ipairs(RELAX_STEPS) do if v > cur then E.relaxSteps = v; return end end
      end, "How many times Relax smooths (1, 3, 5, 10, 25)")
  end

  sec("Select")
  btn("All", opSelectAll, "Select all / none (A)")
  btn("Invert", opSelectInvert, "Invert the selection (Ctrl+I)")
  if edit then
    btn("Linked", function() opSelectLinked() end, "Select linked (L, or double-click)")
    btn("More", function() opSelectGrow(true) end, "Grow the selection (Ctrl+=)")
    btn("Less", function() opSelectGrow(false) end, "Shrink the selection (Ctrl+-)")
  end
  btn("Hide", function() opHide(false) end, "Hide the selection (H; Shift+H hides the rest)")
  btn("Reveal", opReveal, "Show everything hidden (Alt+H)")

  sec("View")
  btn("Front", function() setView(0, 0) end, "Front view (Numpad 1, Ctrl: back)")
  btn("Right", function() setView(90, 0) end, "Right view (Numpad 3, Ctrl: left)")
  btn("Top", function() setView(0, 90) end, "Top view (Numpad 7, Ctrl: bottom)")
  btn("Frame", function() frameSelection(true) end, "Frame the model (Home; . frames the selection)")
  tog("Light", function() return E.shading end, function() E.shading = not E.shading end, "Lighting")
  tog("Floor", function() return E.showFloor end, function() E.showFloor = not E.showFloor end, "Floor grid")
  stepper("Pixel", function() return E.ps end,
    function() E.ps = max(1, E.ps - 1) end, function() E.ps = min(6, E.ps + 1) end, "Size of a 3D view pixel")

  sec("Texture")
  btn("Unwrap", opUnwrap, "Pixel-perfect unwrap, keeps paint (U)", true)
  btn("Layer per shape", opSplitLayers, "Give every shape without one its own texture layer, named after it, and move its paint there", true)
  tog("Cutout", function() return E.cutout end, function() E.cutout = not E.cutout end, "Transparent pixels are holes")
  tog("PSX", function() return E.affine end, function() E.affine = not E.affine end, "PSX-style affine texture warp")
  stepper("Gap", function() return E.gap end,
    function() E.gap = max(0, E.gap - 1) end, function() E.gap = min(16, E.gap + 1) end, "Pixels between unwrapped islands")

  sec("Export")
  btn("OBJ...", function() Ed.exportOBJ(E.sprite) end, "Export .obj + .mtl + .png texture")
  btn("Turntable", function() Ed.turntable(E.sprite) end, "Render a spinning animation as a new sprite")

  sec("Window")
  btn(E.docked and "Float" or "Dock", function() if E.docked then Ops.float() else Ops.dock() end end,
      E.docked and "Show as a floating window" or "Dock beside the sprite editor")
  btn(E.side == "left" and "Menu >" or "< Menu", function() E.side = (E.side == "left") and "right" or "left" end,
      "Move this menu to the other side")
  btn("Close", function() Ops.close() end, "Close the 3D view", true)
  return items
end

-- Lays out the menu: { { item, rect, sub = index of a row's button } ... }
local function layoutSidebar(W, H)
  local x0 = (E.side == "left") and 0 or (W - SB_W)
  local pad, gapx, bh = 5, 3, 17
  local colW = floor((SB_W - pad * 2 - gapx) / 2)
  local y = 4 - (E.sbScroll or 0)
  local col = 0
  local out = {}
  local collapsed = false
  local function newline() if col == 1 then y = y + bh + 2; col = 0 end end
  for _, it in ipairs(sidebarItems()) do
    if it.kind == "section" then
      newline()
      if #out > 0 then y = y + 4 end
      collapsed = E.collapsed[it.text] == true
      out[#out + 1] = { item = it, rect = Rectangle(x0 + 2, y, SB_W - 4, 15) }
      y = y + 18
    elseif not collapsed then
      if it.half then
        out[#out + 1] = { item = it, rect = Rectangle(x0 + pad + col * (colW + gapx), y, colW, bh) }
        if col == 1 then y = y + bh + 2; col = 0 else col = 1 end
      else
        newline()
        local r = Rectangle(x0 + pad, y, SB_W - pad * 2, bh)
        out[#out + 1] = { item = it, rect = r }
        if it.kind == "row" then
          local x = r.x + r.width
          for si = #it.subs, 1, -1 do
            x = x - bh
            out[#out + 1] = { item = it, rect = Rectangle(x, y, bh, bh), sub = si }
            x = x - 1
          end
        end
        y = y + bh + 2
      end
    end
  end
  newline()
  E.sbContentH = y + (E.sbScroll or 0) + 4
  local maxScroll = max(0, E.sbContentH - H)
  if (E.sbScroll or 0) > maxScroll then E.sbScroll = maxScroll end
  return out, x0
end

local function sidebarAt(x, y)
  if not E or not E.canvasW then return false end
  if E.side == "left" then return x < SB_W end
  return x >= E.canvasW - SB_W
end

-- Menu entry under the mouse (a row's small buttons win over the row)
local function hotEntry()
  if not E.uiMouse or not E.sbLayout then return nil end
  local mx, my = E.uiMouse[1], E.uiMouse[2]
  if not sidebarAt(mx, my) then return nil end
  local hit
  for _, e in ipairs(E.sbLayout) do
    if inRect(e.rect, mx, my) and (e.item.kind ~= "row" or e.sub) then
      if e.sub or not hit then hit = e end
    end
  end
  return hit
end

local function runAction(fn)
  local ok, err = pcall(fn)
  if not ok then say(tostring(err)) end
  if E then
    markDirty()
    if Ops.savePrefs then Ops.savePrefs() end
  end
end

local function sidebarClick(x, y)
  E.uiMouse = { x, y }
  local e = hotEntry()
  if not e then return end
  local it = e.item
  if it.kind == "section" then
    E.collapsed[it.text] = not E.collapsed[it.text] or nil
    runAction(function() end)
  elseif e.sub then
    runAction(it.subs[e.sub][2])
  elseif it.act then
    runAction(it.act)
  end
end

local function drawTriangle(gc, x, cy, right)
  gc:beginPath()
  if right then gc:moveTo(x + 1, cy - 4); gc:lineTo(x + 5, cy); gc:lineTo(x + 1, cy + 4)
  else gc:moveTo(x, cy - 2); gc:lineTo(x + 8, cy - 2); gc:lineTo(x + 4, cy + 2) end
  gc:closePath()
  gc:fill()
end

local function drawSidebar(gc, W, H)
  local layout, x0 = layoutSidebar(W, H)
  E.sbLayout = layout
  local th = E.theme
  gc.color = th.face
  gc:fillRect(Rectangle(x0, 0, SB_W, H))
  gc.color = COL.barLine
  gc:fillRect(Rectangle((E.side == "left") and (x0 + SB_W - 1) or x0, 0, 1, H))
  local hot = hotEntry()
  for _, e in ipairs(layout) do
    local it, r = e.item, e.rect
    if r.y + r.height >= 0 and r.y <= H then
      if it.kind == "section" then
        gc.color = (hot == e) and COL.secHot or COL.secBg
        gc:fillRect(r)
        gc.color = th.text
        local mid = r.y + floor(r.height / 2)
        drawTriangle(gc, r.x + 4, mid, E.collapsed[it.text])
        local sz = gc:measureText(it.text)
        gc:fillText(it.text, r.x + 15, r.y + floor((r.height - sz.height) / 2))
      elseif it.kind == "row" then
        if e.sub then
          drawButton(gc, r, it.subs[e.sub][1], false, hot == e)
        else
          local label = it.text
          if it.get then
            local v = it.get()
            label = label .. " " .. ((v == floor(v)) and tostring(floor(v)) or string.format("%.3g", v))
          end
          gc.color = th.text
          local sz = gc:measureText(label)
          gc:fillText(label, r.x + 2, r.y + floor((r.height - sz.height) / 2))
        end
      else
        drawButton(gc, r, it.text, it.kind == "toggle" and it.on(), hot == e)
      end
    end
  end
  -- scroll bar when the menu is taller than the view
  if E.sbContentH > H then
    local bh = max(20, floor(H * H / E.sbContentH))
    local by = floor((E.sbScroll or 0) / (E.sbContentH - H) * (H - bh))
    gc.color = COL.secHot
    gc:fillRect(Rectangle((E.side == "left") and (x0 + SB_W - 4) or (x0 + 2), by, 2, bh))
  end
end

----------------------------------------------------------------------
-- Status bar (bottom of the viewport): hints on the left, counts on the right
----------------------------------------------------------------------
local function statsText()
  local m = E.model
  local hidden = 0
  for _ in pairs(E.hidO) do hidden = hidden + 1 end
  for _ in pairs(E.hidF) do hidden = hidden + 1 end
  local tail = hidden > 0 and string.format("  (%d hidden)", hidden) or ""
  if E.mode == "edit" then
    local o = activeObj()
    if not o then return "" end
    local sv, sf = 0, 0
    for _ in pairs(selectedVerts()) do sv = sv + 1 end
    for _ in pairs(selectedFaces()) do sf = sf + 1 end
    return string.format("Verts %d/%d  Faces %d/%d", sv, #o.verts, sf, #o.faces) .. tail
  end
  local so, v, f = 0, 0, 0
  for oi, o in ipairs(m.objects) do
    if E.selObjs[oi] then so = so + 1 end
    v, f = v + #o.verts, f + #o.faces
  end
  return string.format("Objects %d/%d  Verts %d  Faces %d", so, #m.objects, v, f) .. tail
end

local function currentHint()
  if E.modal then
    if E.modal.kind == "inset" then
      return "Move the mouse or type a thickness  LMB/Enter confirm  RMB/Esc cancel  Ctrl snap"
    end
    return "LMB/Enter confirm  RMB/Esc cancel  X Y Z axis  Shift+X/Y/Z plane  type a value  Ctrl snap" ..
           (E.modal.prop and "  Wheel reach" or "")
  end
  if E.loopcut then return "Hover an edge  Wheel number of cuts  LMB cut  Esc cancel" end
  if E.pendingMirror then return "Mirror: press X, Y or Z (any other key cancels)" end
  local e = hotEntry()
  if e then
    if e.item.kind == "section" then
      return (E.collapsed[e.item.text] and "Show " or "Hide ") .. e.item.text
    end
    return e.item.tip
  end
  if E.uiMouse then
    for i = #E.hits, 1, -1 do
      local h = E.hits[i]
      if inRect(h.rect, E.uiMouse[1], E.uiMouse[2]) then return h.tip end
    end
  end
  if isPaintTool() then return "LMB paint  Alt pick color  Ctrl+Wheel brush size  RMB orbit  Wheel zoom" end
  if E.mode == "edit" then
    return "LMB select  G R S  E extrude  I inset  Ctrl+R loop cut  M merge  F fill  H hide  RMB orbit"
  end
  return "LMB select  G R S  Shift+A add  Shift+D duplicate  H hide  Tab edit  RMB orbit  Shift+RMB pan"
end

local function drawStatus(gc, X, VW, H)
  local y = H - STAT_H
  gc.color = COL.bar
  gc:fillRect(Rectangle(X, y, VW, STAT_H))
  gc.color = COL.barLine
  gc:fillRect(Rectangle(X, y - 1, VW, 1))
  local stats = E.sprite and statsText() or ""
  local sz = gc:measureText(stats)
  local ty = y + floor((STAT_H - sz.height) / 2)
  gc.color = COL.text
  gc:fillText(stats, X + VW - sz.width - 8, ty)
  gc.color = COL.dim
  gc:fillText(fitText(gc, currentHint() or "", VW - sz.width - 24), X + 8, ty)
end

----------------------------------------------------------------------
-- Viewport
----------------------------------------------------------------------
local tintTable = setmetatable({}, { __index = function(t, c)
  local r = floor((c & 255) * 0.65 + 255 * 0.35)
  local g = floor(((c >> 8) & 255) * 0.65 + 150 * 0.35)
  local b = floor(((c >> 16) & 255) * 0.65 + 40 * 0.35)
  local v = r | (g << 8) | (b << 16) | (c & 0xff000000)
  t[c] = v
  return v
end })

-- The 3D viewport's part of the canvas (the rest is the side menu)
local function viewport(W)
  local vw = max(40, W - SB_W)
  local vx = (E.side == "left") and SB_W or 0
  return vx, vw
end

local function render(W, H)
  local ps = E.ps
  local vx, vw = viewport(W)
  local V0 = view.makeView(vw, H, E.cam)
  local V = view.scaled(V0, 1)
  V.cx, V.ox = V0.cx + vx, vx
  E.V, E.vx, E.vw = V, vx, vw
  E.aspect = vw / max(1, H)
  local RW, RH = ceil(vw / ps), ceil(H / ps)
  if E.texDirty then
    E.texDirty = false
    E.tex, E.tw, E.th = readTexture(E.sprite, E.frameNo)
    E.renderDirty = true
  end
  if E.renderDirty or not E.img or E.lastW ~= vw or E.lastH ~= H then
    E.T = view.target(RW, RH, E.T)
    view.clear(E.T)
    if E.shadingMode ~= "wire" then
      local tints
      if E.mode == "edit" and E.selMode == "face" and anySelected(E.selF) then
        tints = {}
        local o = activeObj()
        for fi in pairs(E.selF) do if o and o.faces[fi] then tints[o.faces[fi]] = tintTable end end
      end
      local solid = E.shadingMode == "solid"
      local tex, tw, th = E.tex, E.tw, E.th
      if solid then tex, tw, th = SOLID_TEX, 1, 1 end
      view.drawModel(E.T, view.scaled(V0, 1 / ps), E.model, tex, tw, th,
        { cull = not xray(), shading = E.shading or solid, affine = E.affine and not solid,
          cutout = E.cutout and not solid, tintFaces = tints, hiddenObjs = E.hidO, hiddenFaces = E.hidF })
    end
    E.img = view.toImage(E.T, E.img)
    E.renderDirty = false
    E.lastW, E.lastH = vw, H
  end
end

local function drawViewport(gc, W, H)
  if E.needFrame then
    -- frame once the view's real size (aspect) is known
    local _, vw = viewport(W)
    E.aspect = vw / max(1, H)
    E.needFrame = false
    frameSelection(true)
  end
  render(W, H)
  local V, X, VW = E.V, E.vx, E.vw
  gc:save()
  gc:beginPath()
  gc:rect(Rectangle(X, 0, VW, H))
  gc:clip()
  if E.showFloor then drawFloor(gc, V) end
  if E.shadingMode ~= "wire" then
    gc.color = Color { r = 255, g = 255, b = 255, a = 255 } -- drawImage uses the paint alpha
    gc:drawImage(E.img, Rectangle(0, 0, E.img.width, E.img.height),
                 Rectangle(X, 0, E.img.width * E.ps, E.img.height * E.ps))
  end
  for oi, o in ipairs(E.model.objects) do
    if not E.hidO[o] and not (E.mode == "edit" and oi == E.active) then
      local selected = E.mode == "object" and E.selObjs[oi]
      if selected then
        drawObjectEdges(gc, V, o, oi == E.active and COL.active or COL.sel, nil)
      elseif E.shadingMode == "wire" then
        drawObjectEdges(gc, V, o, E.mode == "edit" and COL.wireDim or COL.wire, nil)
      end
    end
  end
  if E.mode == "edit" then drawEditOverlay(gc, V) end
  drawLoopCutPreview(gc, V)
  drawPropCircle(gc, V)
  if E.boxSel then
    local b = E.boxSel
    gc.color = COL.box
    gc:strokeRect(Rectangle(min(b.x0, b.x1), min(b.y0, b.y1), abs(b.x1 - b.x0) + 1, abs(b.y1 - b.y0) + 1))
  end
  if not E.modal then drawBrushPreview(gc, V) end
  drawGizmo(gc, V, X, VW)
  -- running tool and messages, under the header
  local y = E.hdrH + 6
  local M = E.modal
  if M then
    local text = M.label:upper() .. constraintText(M) .. "   " .. M.info
    if M.prop then text = text .. string.format("   reach %.3g", E.propR) end
    y = toast(gc, X + 6, y, text, COL.warn)
  elseif E.loopcut then
    y = toast(gc, X + 6, y, "LOOP CUT   " .. E.loopcut.count .. (E.loopcut.count == 1 and " cut" or " cuts"), COL.warn)
  elseif E.pendingMirror then
    y = toast(gc, X + 6, y, "MIRROR   press X, Y or Z", COL.warn)
  end
  if E.message then toast(gc, X + 6, y, E.message, COL.text) end
  gc:restore()
end

local function onPaint(ev)
  local gc = ev.context
  local W, H = gc.width, gc.height
  gc.antialias = false
  gc.color = COL.bg
  gc:fillRect(Rectangle(0, 0, W, H))
  if not E then return end
  E.canvasW, E.canvasH = W, H
  themeColors(gc)
  E.hits = {}
  local vx, vw = viewport(W)
  layoutHeader(gc, vx, vw)
  if E.sprite then
    local ok, err = pcall(drawViewport, gc, W, H)
    if not ok then
      gc.color = COL.warn
      gc:fillText("Error: " .. tostring(err), vx + 8, E.hdrH + 30)
    end
  else
    gc.color = COL.dim
    gc:fillText("Open or select a sprite to see it in 3D", vx + 12, E.hdrH + 12)
  end
  drawHeader(gc, vx, vw)
  drawStatus(gc, vx, vw, H)
  drawSidebar(gc, W, H)
end

----------------------------------------------------------------------
-- Input
----------------------------------------------------------------------
local drag = nil

local function repaint() if dlg then dlg:repaint() end end

-- UI under the mouse: "sidebar", "header", "status", a clickable hit, or nil
local function uiArea(x, y)
  if sidebarAt(x, y) then return "sidebar" end
  for i = #(E.hits or {}), 1, -1 do
    if inRect(E.hits[i].rect, x, y) then return E.hits[i] end
  end
  if E.canvasH and E.vx and x >= E.vx and x < E.vx + E.vw then
    if y < (E.hdrH or 22) then return "header" end
    if y >= E.canvasH - STAT_H then return "status" end
  end
  return nil
end

local function inGizmo(x, y)
  local g = E.giz
  return g ~= nil and (x - g.x) ^ 2 + (y - g.y) ^ 2 <= g.r * g.r
end

local function updateHover(mx, my)
  E.hover = nil
  if E.loopcut then
    local o = activeObj()
    E.loopcut.edge = o and view.pickEdge(o, E.V, mx, my, 14, xray()) or nil
    return
  end
  if isPaintTool() and E.V then
    local hit = view.pickFace(E.model, E.V, mx, my, pickOpts())
    if hit then hit.paint = true; E.hover = hit end
  end
end

local function paintAt(mx, my)
  local hit = view.pickFace(E.model, E.V, mx, my, pickOpts())
  E.hover = hit
  if not hit then drag.lastFace = nil; return end
  hit.paint = true
  strokeTarget(drag.stroke, hit.oi) -- the layer of the object under the brush
  local tx, ty = floor(hit.u), floor(hit.v)
  local key = hit.oi * 100000 + hit.fi
  if drag.lastFace == key and drag.lastTx then
    strokeLine(drag.stroke, drag.lastTx, drag.lastTy, tx, ty)
  else
    strokeDab(drag.stroke, tx, ty)
  end
  drag.lastFace, drag.lastTx, drag.lastTy = key, tx, ty
  markDirty()
end

local function onMouseDown(ev)
  E.message = nil
  local b = ev.button
  local ui = uiArea(ev.x, ev.y)
  if ui then
    if not E.modal and b == MouseButton.LEFT then
      if ui == "sidebar" then sidebarClick(ev.x, ev.y)
      elseif type(ui) == "table" and ui.act then runAction(ui.act) end
    end
    repaint(); return
  end
  if not E.sprite then return end
  E.mx, E.my = ev.x, ev.y
  if E.modal then
    if b == MouseButton.LEFT then confirmModal() elseif b == MouseButton.RIGHT then cancelModal() end
    repaint(); return
  end
  if E.loopcut then
    if b == MouseButton.LEFT then applyLoopCut() elseif b == MouseButton.RIGHT then E.loopcut = nil end
    repaint(); return
  end
  E.pendingMirror = nil
  if b == MouseButton.RIGHT or b == MouseButton.MIDDLE or (b == MouseButton.LEFT and (ev.spaceKey or inGizmo(ev.x, ev.y))) then
    drag = { mode = ev.shiftKey and "pan" or "orbit", x = ev.x, y = ev.y }
    return
  end
  if b ~= MouseButton.LEFT then return end
  if isPaintTool() then
    local tool = toolId()
    if ev.altKey or tool == "eyedropper" then
      local hit = view.pickFace(E.model, E.V, ev.x, ev.y, pickOpts())
      if hit then pickColorAt(hit) end
    elseif tool == "paint_bucket" then
      if canEdit() then
        local hit = view.pickFace(E.model, E.V, ev.x, ev.y, pickOpts())
        if hit then bucketFill(hit) end
      end
    elseif canEdit() then
      local erase = tool == "eraser"
      drag = { mode = "paint", stroke = { erase = erase, preview = previewValue(erase),
                                          byLayer = {}, order = {}, layerOf = {} } }
      paintAt(ev.x, ev.y)
    end
  else
    drag = { mode = "select", x0 = ev.x, y0 = ev.y, add = ev.shiftKey }
  end
  repaint()
end

local function onMouseMove(ev)
  local ui = (not drag) and uiArea(ev.x, ev.y) or nil
  local gizHot = (not drag) and inGizmo(ev.x, ev.y)
  local changed = (ui ~= nil) or (E.uiMouse ~= nil) or (gizHot ~= E.gizHot)
  E.uiMouse = ui and { ev.x, ev.y } or nil
  E.gizHot = gizHot
  if ui and not E.modal then repaint(); return end
  if not E.sprite then if changed then repaint() end return end
  E.mx, E.my = ev.x, ev.y
  if E.modal then updateModal(ev.x, ev.y, ev); repaint(); return end
  if drag then
    local c = E.cam
    if drag.mode == "orbit" then
      c.yaw = c.yaw - (ev.x - drag.x) * 0.01
      c.pitch = clamp(c.pitch + (ev.y - drag.y) * 0.01, -pi / 2, pi / 2)
      markDirty()
    elseif drag.mode == "pan" then
      local V = E.V
      local k = view.ppuAt(V, c.tx, c.ty, c.tz)
      local dx, dy = ev.x - drag.x, ev.y - drag.y
      c.tx = c.tx - (V.rx * dx - V.ux * dy) / k
      c.ty = c.ty - (V.ry * dx - V.uy * dy) / k
      c.tz = c.tz - (V.rz * dx - V.uz * dy) / k
      markDirty()
    elseif drag.mode == "select" then
      if abs(ev.x - drag.x0) + abs(ev.y - drag.y0) > 4 then
        E.boxSel = { x0 = drag.x0, y0 = drag.y0, x1 = ev.x, y1 = ev.y }
      end
    elseif drag.mode == "paint" then
      paintAt(ev.x, ev.y)
    end
    drag.x, drag.y = ev.x, ev.y
  else
    updateHover(ev.x, ev.y)
  end
  repaint()
end

local function onMouseUp(ev)
  if drag then
    if drag.mode == "select" then
      if E.boxSel then boxSelect(drag.x0, drag.y0, ev.x, ev.y, drag.add)
      else clickSelect(ev.x, ev.y, drag.add) end
      E.boxSel = nil
      markDirty()
    elseif drag.mode == "paint" then
      commitStroke(drag.stroke)
    end
  end
  drag = nil
  repaint()
end

local function onDoubleClick(ev)
  if uiArea(ev.x, ev.y) then return end
  if not isPaintTool() and E.mode == "edit" then
    opSelectLinked(ev.x, ev.y)
    markDirty()
    repaint()
  end
end

local function onWheel(ev)
  local d = ev.deltaY or 0
  if d == 0 then return end
  if sidebarAt(ev.x, ev.y) then
    E.sbScroll = max(0, (E.sbScroll or 0) + (d > 0 and 30 or -30))
    repaint(); return
  end
  if E.modal then
    if E.modal.prop then
      E.propR = clamp(E.propR * (d < 0 and 1.15 or 1 / 1.15), 0.5, 512)
      updateModal(E.mx, E.my, ev)
    end
  elseif E.loopcut then
    E.loopcut.count = clamp(E.loopcut.count + (d < 0 and 1 or -1), 1, 32)
  elseif ev.ctrlKey and isPaintTool() then
    local b = app.brush
    app.brush = Brush { type = b.type, size = clamp((b.size or 1) + (d < 0 and 1 or -1), 1, 64) }
  else
    E.cam.dist = clamp(E.cam.dist * (1.12 ^ d), 0.5, 100000)
    markDirty()
  end
  repaint()
end

toggleMode = function()
  if E.modal then return end
  if E.mode == "object" then
    local o = activeObj()
    if not o then return end
    E.hidO[o] = nil
    E.mode = "edit"
    clearSel()
  else
    E.mode = "object"
    E.selObjs = { [E.active] = true }
  end
  markDirty()
end

setSelMode = function(m)
  if E.selMode == m then return end
  -- convert the selection (vertex and edge modes both keep vertices)
  local o = activeObj()
  if o then
    if m == "face" then E.selF = core.facesUsingVerts(o, E.selV, true)
    elseif E.selMode == "face" then E.selV = core.vertsOfFaces(o, E.selF) end
  end
  E.selMode = m
  markDirty()
end

local SEL_KEYS = { Digit1 = "vert", Digit2 = "edge", Digit3 = "face" }

local function onKeyDown(ev)
  local code, key = ev.code, ev.key
  local ctrl, shift, alt = ev.ctrlKey, ev.shiftKey, ev.altKey
  local handled = true
  E.message = nil
  if E.modal then
    local M = E.modal
    if code == "Escape" then cancelModal()
    elseif code == "Enter" or code == "NumpadEnter" then confirmModal()
    elseif code == "KeyX" or code == "KeyY" or code == "KeyZ" then setModalAxis(code:sub(4), shift)
    elseif M.kind ~= "inset" and (code == "KeyG" or code == "KeyR" or code == "KeyS") then
      local kind = code == "KeyG" and "grab" or code == "KeyR" and "rotate" or "scale"
      if kind ~= M.kind then
        resetModalVerts(M)
        M.kind, M.label, M.axis, M.axisName, M.plane, M.planeName, M.num = kind, kind, nil, nil, nil, nil, ""
        updateModal(E.mx, E.my, ev)
      end
    elseif modalNumKey(code) then updateModal(E.mx, E.my, ev)
    else handled = false end
  elseif E.pendingMirror then
    E.pendingMirror = nil
    if code == "KeyX" or code == "KeyY" or code == "KeyZ" then opMirror(code:sub(4)) end
  elseif E.loopcut and code == "Escape" then
    E.loopcut = nil
  elseif ctrl and code == "KeyZ" then
    if shift then app.command.Redo() else app.command.Undo() end
  elseif ctrl and code == "KeyY" then app.command.Redo()
  elseif ctrl and code == "KeyR" then opLoopCut()
  elseif ctrl and code == "KeyJ" then opSeparateJoin(true)
  elseif ctrl and code == "KeyD" then opDuplicate(false)
  elseif ctrl and code == "KeyI" then opSelectInvert()
  elseif ctrl and code == "KeyM" then
    if canEdit() then E.pendingMirror = true end
  elseif ctrl and (code == "Equal" or code == "NumpadAdd") then opSelectGrow(true)
  elseif ctrl and (code == "Minus" or code == "NumpadSubtract") then opSelectGrow(false)
  elseif shift and code == "KeyD" then opDuplicate(true)
  elseif shift and code == "KeyA" then addShape()
  elseif shift and code == "KeyH" then opHide(true)
  elseif alt and code == "KeyH" then opReveal()
  elseif shift and code == "KeyZ" then setShading(E.shadingMode == "wire" and "texture" or "wire")
  elseif alt and code == "KeyZ" then E.xray = not E.xray
  elseif code == "Tab" then toggleMode()
  elseif code == "KeyG" then startModal("grab")
  elseif code == "KeyR" then startModal("rotate")
  elseif code == "KeyS" then startModal("scale")
  elseif code == "KeyE" then opExtrude()
  elseif code == "KeyI" then opInset()
  elseif code == "KeyM" then opMerge()
  elseif code == "KeyF" then opFill()
  elseif code == "KeyH" then opHide(false)
  elseif code == "KeyO" then
    E.prop = not E.prop
    say("Proportional editing " .. (E.prop and "on (wheel while moving sets the reach)" or "off"))
  elseif code == "KeyX" or code == "Delete" then opDelete()
  elseif code == "KeyN" then opFlip()
  elseif code == "KeyA" then opSelectAll()
  elseif code == "KeyL" then opSelectLinked(E.mx, E.my)
  elseif code == "KeyP" then opSeparateJoin(E.mode == "object")
  elseif code == "KeyU" then opUnwrap()
  elseif code == "KeyZ" then setShading(SHADING_NEXT[E.shadingMode] or "texture")
  elseif E.mode == "edit" and SEL_KEYS[code] then setSelMode(SEL_KEYS[code])
  elseif code == "Digit1" or code == "Numpad1" then setView(ctrl and 180 or 0, 0)
  elseif code == "Digit3" or code == "Numpad3" then setView(ctrl and -90 or 90, 0)
  elseif code == "Digit7" or code == "Numpad7" then setView(0, ctrl and -90 or 90)
  elseif code == "Digit5" or code == "Numpad5" then E.cam.ortho = not E.cam.ortho
  elseif code == "Home" or code == "Period" or code == "NumpadDecimal" or key == "." then frameSelection(code == "Home")
  elseif code == "Minus" or code == "NumpadSubtract" then E.grid = max(0.25, E.grid / 2); say("Grid " .. E.grid)
  elseif code == "Equal" or code == "NumpadAdd" then E.grid = min(64, E.grid * 2); say("Grid " .. E.grid)
  elseif code == "Escape" then clearSel(); E.selObjs = {}
  else handled = false end
  if handled then
    if ev.stopPropagation then ev.stopPropagation() end
    markDirty()
    if Ops.savePrefs then Ops.savePrefs() end
    repaint()
  end
end


----------------------------------------------------------------------
-- Turntable / OBJ (also usable without the window)
----------------------------------------------------------------------
local function renderFrame(m, tex, tw, th, cam, W, H, shading, cutout)
  local T = view.target(W, H)
  view.clear(T)
  view.drawModel(T, view.makeView(W, H, cam), m, tex, tw, th, { cull = true, shading = shading, cutout = cutout })
  return view.toImage(T)
end

-- Camera that fits the whole model in a W x H image
function Ed.fitCamera(m, W, H, yawDeg, pitchDeg, ortho)
  local x0, y0, z0, x1, y1, z1 = core.bounds(m)
  if not x0 then x0, y0, z0, x1, y1, z1 = -1, 0, -1, 1, 1, 1 end
  local cam = { yaw = rad(yawDeg or -35), pitch = rad(pitchDeg or 28), fov = rad(40), ortho = ortho and true or false,
                tx = (x0 + x1) / 2, ty = (y0 + y1) / 2, tz = (z0 + z1) / 2 }
  local radius = max(0.5, sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2 + (z1 - z0) ^ 2) / 2)
  local focal = (H / 2) / math.tan(cam.fov / 2)
  if cam.ortho then
    cam.dist = focal / (min(W, H) * 0.48 / radius) -- the bounding sphere fits the smaller side
  else
    cam.dist = radius / math.sin(cam.fov / 2) * 1.05 * max(1, H / W)
  end
  return cam
end

-- Renders the model of spr to a new RGB image.
-- o: width, height, cam (or yaw, pitch, ortho), shading, cutout, frame
function Ed.renderModel(spr, m, o)
  o = o or {}
  local W, H = max(8, floor(o.width or 256)), max(8, floor(o.height or 256))
  local tex, tw, th = readTexture(spr, o.frame or (app.frame and app.frame.frameNumber) or 1)
  local cam = o.cam or Ed.fitCamera(m, W, H, o.yaw, o.pitch, o.ortho)
  return renderFrame(m, tex, tw, th, cam, W, H, o.shading ~= false, o.cutout)
end

-- Renders a spinning animation into a new sprite (returned)
function Ed.makeTurntable(spr, m, o)
  o = o or {}
  local W, H, n = max(8, floor(o.width or 128)), max(8, floor(o.height or 128)), max(1, floor(o.frames or 16))
  local tex, tw, th = readTexture(spr, app.frame and app.frame.frameNumber or 1)
  local cam = Ed.fitCamera(m, W, H, 0, o.pitch or 30, o.ortho ~= false)
  local imgs = {}
  for i = 1, n do
    cam.yaw = 2 * pi * (i - 1) / n
    imgs[i] = renderFrame(m, tex, tw, th, cam, W, H, o.shading ~= false, o.cutout)
  end
  local out = Sprite(W, H, ColorMode.RGB)
  app.sprite = out -- transactions apply to the active sprite
  app.transaction("Turntable", function()
    out.layers[1].name = "Turntable"
    for i = 1, n do
      if i > 1 then out:newEmptyFrame() end
      out:newCel(out.layers[1], i, imgs[i], Point(0, 0))
      out.frames[i].duration = max(1, o.duration or 100) / 1000
    end
  end)
  app.refresh()
  return out
end

-- Writes path (.obj) plus a .mtl and the texture as .png next to it
function Ed.writeOBJ(spr, m, path)
  local stem = app.fs.filePathAndTitle(path)
  local title = app.fs.fileTitle(path)
  -- The texture as PNG, written directly (Aseprite's save path can stop on
  -- "format doesn't support layers" style prompts)
  local img = Image(spr.width, spr.height, ColorMode.RGB)
  img:drawSprite(spr, app.frame and app.frame.frameNumber or 1)
  local f = io.open(stem .. ".png", "wb")
  if not f then error("Can't write " .. stem .. ".png") end
  f:write(core.encodePNG(img.width, img.height, img.bytes))
  f:close()
  f = io.open(stem .. ".mtl", "w")
  if f then
    f:write("newmtl texture\nKd 1 1 1\nmap_Kd " .. title .. ".png\n")
    f:close()
  end
  f = io.open(path, "w")
  if not f then error("Can't write " .. path) end
  f:write(core.toOBJ(m, spr.width, spr.height, title .. ".mtl"))
  f:close()
  return path
end

function Ed.turntable(spr)
  spr = spr or app.sprite
  if not spr then return end
  local m = (E and E.sprite == spr) and E.model or Ed.loadModel(spr)
  local x0, y0, z0, x1, y1, z1 = core.bounds(m)
  if not x0 then return end
  local size = max(x1 - x0, y1 - y0, z1 - z0)
  local d = Dialog { title = "Render Turntable" }
  d:number { id = "w", label = "Size", text = tostring(max(32, ceil(size * 1.6))), decimals = 0 }
  d:number { id = "h", text = tostring(max(32, ceil(size * 1.6))), decimals = 0 }
  d:slider { id = "frames", label = "Frames", min = 4, max = 64, value = 16 }
  d:slider { id = "pitch", label = "Camera angle", min = -60, max = 89, value = 30 }
  d:combobox { id = "proj", label = "Projection", option = "Orthographic", options = { "Orthographic", "Perspective" } }
  d:check { id = "shade", label = "Lighting", selected = true }
  d:check { id = "cutout", text = "Transparent pixels are holes", selected = E and E.cutout or false }
  d:number { id = "dur", label = "Frame ms", text = "100", decimals = 0 }
  d:button { id = "ok", text = "Render", focus = true }
  d:button { id = "cancel", text = "Cancel" }
  d:show()
  if not d.data.ok then return end
  Ed.makeTurntable(spr, m, { width = d.data.w, height = d.data.h, frames = d.data.frames, pitch = d.data.pitch,
    ortho = d.data.proj == "Orthographic", shading = d.data.shade, cutout = d.data.cutout, duration = d.data.dur })
end

function Ed.exportOBJ(spr)
  spr = spr or app.sprite
  if not spr then return end
  local m = (E and E.sprite == spr) and E.model or Ed.loadModel(spr)
  local base = spr.filename
  if base == "" or not app.fs.isFile(base) then base = app.fs.joinPath(app.fs.userDocsPath, "model") end
  base = app.fs.filePathAndTitle(base)
  local d = Dialog { title = "Export OBJ" }
  d:file { id = "path", label = "File", save = true, filename = base .. ".obj", filetypes = { "obj" } }
  d:button { id = "ok", text = "Export", focus = true }
  d:button { id = "cancel", text = "Cancel" }
  d:show()
  if not d.data.ok or not d.data.path or d.data.path == "" then return end
  local ok, err = pcall(Ed.writeOBJ, spr, m, d.data.path)
  if not ok then app.alert(tostring(err)); return end
  if E then say("Exported " .. app.fs.fileName(d.data.path) .. " (+ .mtl, .png)"); repaint() end
end

----------------------------------------------------------------------
-- Window: floating or docked beside the sprite editor; it follows the
-- active sprite.
----------------------------------------------------------------------
local PREFS = MODEL3D_PREFS or {}

local function dockWidth()
  local w = 420
  pcall(function()
    local scale = (app.preferences.general.ui_scale or 1)
    w = max(320, floor(app.window.width / scale * 0.42))
  end)
  return w
end

function Ops.savePrefs()
  if not E then return end
  PREFS.side, PREFS.ps, PREFS.gap = E.side, E.ps, E.gap
  PREFS.shadingMode = E.shadingMode
  local list = {}
  for name, on in pairs(E.collapsed) do if on then list[#list + 1] = name end end
  table.sort(list)
  PREFS.collapsed = table.concat(list, ",")
  -- a dock that failed (both sides taken) doesn't change the user's choice
  if not E.dockFallback then PREFS.docked = E.docked end
end

-- Docks d on the preferred side, else on the other one
local function dockDialog(d)
  local first = PREFS.dockSide or "right"
  local other = (first == "left") and "right" or "left"
  local ok, err = pcall(function() d:dock { side = first, width = dockWidth() } end)
  if ok then return true end
  ok = pcall(function() d:dock { side = other, width = dockWidth() } end)
  return ok, err
end

local function onSpriteChange()
  if not E or not E.sprite then return end
  E.texDirty = true
  local ok, p = pcall(function() return E.sprite.properties(PROP) end)
  if not ok then return end
  local rev = tonumber(p.rev) or 0
  if rev ~= E.rev and not E.modal then
    E.model = Ed.loadModel(E.sprite)
    E.hidO, E.hidF = {}, {} -- (hidden state refers to the old mesh tables)
    E.rev = rev
    clearSel()
    E.selObjs = {}
    if E.active > #E.model.objects then E.active = 1 end
    if E.mode == "edit" and not activeObj() then E.mode = "object" end
  end
  markDirty()
  repaint()
end

local function unbindSprite()
  if E and E.sprite then
    local spr = E.sprite
    pcall(function() spr.events:off(onSpriteChange) end)
  end
  if E then E.sprite = nil end
end

-- Shows spr (or nothing) in the 3D view
local function bindSprite(spr)
  if E.modal then pcall(confirmModal) end
  E.loopcut, drag, E.boxSel, E.hover = nil, nil, nil, nil
  unbindSprite()
  E.sprite = spr
  if not spr then markDirty(); return end
  pcall(Ed.setupSprite, spr)
  E.model, E.rev = Ed.loadModel(spr)
  E.hidO, E.hidF, E.pendingMirror = {}, {}, nil
  E.frameNo = app.frame and app.frame.frameNumber or 1
  E.mode, E.active, E.selObjs = "object", 1, { [1] = true }
  clearSel()
  E.texDirty, E.renderDirty = true, true
  frameSelection(true)
  E.needFrame = true
  spr.events:on("change", onSpriteChange)
  if dlg and not E.docked then
    pcall(function() dlg:modify { title = "3D Model - " .. app.fs.fileTitle(spr.filename) } end)
  end
end

local function onSiteChange()
  if not E then return end
  local spr = app.sprite
  if spr ~= E.sprite then
    bindSprite(spr)
    repaint()
  elseif spr and app.frame and app.frame.frameNumber ~= E.frameNo then
    E.frameNo = app.frame.frameNumber
    E.texDirty = true
    repaint()
  end
end

local function onBeforeCommand(ev)
  -- leaving a transform half done would lose it: confirm it first
  if E and E.modal and (ev.name == "SaveFile" or ev.name == "SaveFileAs" or ev.name == "SaveFileCopyAs") then
    confirmModal()
  end
end

-- Releases everything (the window is already closed or undocked)
local function teardown()
  if E and E.modal then pcall(confirmModal) end
  unbindSprite()
  pcall(function() app.events:off(onSiteChange) end)
  pcall(function() app.events:off(onBeforeCommand) end)
  dlg = nil
  E = nil
end


function Ops.dock()
  if not dlg or E.docked then return end
  E.reparenting = true
  pcall(function() dlg:close() end)
  E.reparenting = false
  E.docked, E.dockFallback = true, false
  local ok, err = dockDialog(dlg)
  if not ok then
    E.docked = false
    dlg:show { wait = false }
    say("Couldn't dock: " .. tostring(err))
  end
  Ops.savePrefs()
end

function Ops.float()
  if not dlg or not E.docked then return end
  dlg:undock()
  E.docked, E.dockFallback = false, false
  dlg:show { wait = false }
  Ops.savePrefs()
end

function Ops.close()
  if not dlg then return end
  local d = dlg
  if E and E.docked then
    pcall(function() d:close() end) -- docked: no onclose event
    teardown()
  else
    pcall(function() d:close() end) -- fires onclose -> teardown
  end
end

function Ed.close() Ops.close() end

function Ed.open(opts)
  opts = opts or {}
  if not app.sprite then app.alert("Open or create a sprite first."); return end
  if dlg and E then
    if E.sprite ~= app.sprite then bindSprite(app.sprite) end
    repaint()
    return
  end

  E = {
    sprite = nil, frameNo = 1, model = core.newModel(), rev = 0,
    mode = "object", selMode = "vert", active = 1, selObjs = {}, selV = {}, selF = {},
    cam = { yaw = rad(-35), pitch = rad(28), dist = 40, tx = 0, ty = 0, tz = 0, fov = rad(50), ortho = false },
    ps = PREFS.ps or 2, gap = PREFS.gap or 2, grid = 1, snap = true, xray = false, shading = true,
    affine = false, showFloor = true, cutout = false,
    side = PREFS.side or "left", docked = false, sbScroll = 0,
    shadingMode = PREFS.shadingMode or "texture", hidO = {}, hidF = {}, prop = false, propR = 8,
    collapsed = {}, hits = {}, hdrH = 22,
    texDirty = true, renderDirty = true, mx = 0, my = 0,
  }
  for name in tostring(PREFS.collapsed or "Export"):gmatch("[^,]+") do E.collapsed[name] = true end
  bindSprite(app.sprite)
  app.events:on("sitechange", onSiteChange)
  app.events:on("beforecommand", onBeforeCommand)

  local d = Dialog {
    title = "3D Model - " .. app.fs.fileTitle(app.sprite.filename), resizeable = true,
    onclose = function() if E and not E.reparenting then teardown() end end,
  }
  dlg = d
  d:canvas { id = "view", width = 700, height = 440, hexpand = true, vexpand = true,
    onpaint = onPaint, onmousedown = onMouseDown, onmousemove = onMouseMove, onmouseup = onMouseUp,
    ondblclick = onDoubleClick, onwheel = onWheel, onkeydown = onKeyDown }
  local wantDock = PREFS.docked ~= false
  if opts.dock ~= nil then wantDock = opts.dock end
  if not wantDock then
    d:show { wait = false }
  else
    -- docked beside the sprite editor by default
    E.docked = true
    if not dockDialog(d) then
      E.docked, E.dockFallback = false, true
      d:show { wait = false }
    end
  end
  Ops.savePrefs()
end

-- Used by the Model3D scripting API (api.lua)
Ed.readTexture = readTexture
Ed.unwrapSprite = unwrapModel -- (gap, sprite, model), inside a transaction
Ed.isOpen = function() return E ~= nil end
Ed.isDocked = function() return E ~= nil and E.docked == true end
Ed.boundSprite = function() return E and E.sprite end
-- Sets the 3D view's camera (degrees); frame = true fits the model first
function Ed.setCamera(t)
  if not E then return false end
  local c = E.cam
  if t.frame then frameSelection(true) end
  if t.yaw then c.yaw = rad(t.yaw) end
  if t.pitch then c.pitch = rad(clamp(t.pitch, -90, 90)) end
  if t.dist then c.dist = max(0.5, t.dist) end
  if t.target then c.tx, c.ty, c.tz = t.target[1] or c.tx, t.target[2] or c.ty, t.target[3] or c.tz end
  if t.ortho ~= nil then c.ortho = t.ortho and true or false end
  markDirty(); repaint()
  return true
end
function Ed.getCamera()
  if not E then return nil end
  local c = E.cam
  return { yaw = deg(c.yaw), pitch = deg(c.pitch), dist = c.dist, target = { c.tx, c.ty, c.tz }, ortho = c.ortho }
end
-- Shows a selection in the 3D view (so the user sees what an agent works on)
function Ed.setSelection(t)
  if not E or E.modal then return false end
  local nobj = #E.model.objects
  if t.object then E.active = clamp(t.object, 1, max(1, nobj)) end
  if t.mode == "edit" then
    E.mode = "edit"
    if t.faces then
      E.selMode, E.selF, E.selV = "face", {}, {}
      for _, fi in ipairs(t.faces) do E.selF[fi] = true end
    elseif t.verts then
      E.selMode, E.selF, E.selV = "vert", {}, {}
      for _, vi in ipairs(t.verts) do E.selV[vi] = true end
    end
  else
    E.mode = "object"
    E.selObjs = {}
    for _, oi in ipairs(t.objects or { E.active }) do E.selObjs[oi] = true end
  end
  E.message = t.message
  markDirty(); repaint()
  return true
end
function Ed.say(msg) if E then E.message = msg; repaint() end end

-- For tests
Ed._state = function() return E end
Ed._unwrap = unwrapModel
Ed._input = { down = function(ev) onMouseDown(ev) end, move = function(ev) onMouseMove(ev) end,
              up = function(ev) onMouseUp(ev) end, key = function(ev) onKeyDown(ev) end,
              wheel = function(ev) onWheel(ev) end }
Ed._readTexture = readTexture
Ed._renderFrame = renderFrame
return Ed
