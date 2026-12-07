----------------------------------------------------------------------
-- Model3D: scripting API for the 3D editor (for agents and scripts)
--
-- Works on the active sprite's model. Every edit is one undo step (an
-- Aseprite transaction) and an open 3D view updates right away.
-- Call Model3D.help() for the reference.
----------------------------------------------------------------------
local floor, ceil, sqrt, abs, min, max, pi = math.floor, math.ceil, math.sqrt, math.abs, math.min, math.max, math.pi
local sin, cos, rad = math.sin, math.cos, math.rad

local core = MODEL3D_CORE
local Ed = MODEL3D_EDITOR
local TL = MODEL3D_TEXLAYERS
local PROP = "model3d"
local A = {}

local HELP = [[
Model3D - scripting API of the 3D editor (Model 3D extension)
The sprite is the model's texture; the mesh is saved in the sprite.
Units: 1 world unit = 1 texture pixel. Y is up, the floor is y = 0,
+Z is the front. Objects, faces and vertices are 1-based indices.
Every edit is one undo step; an open 3D view updates live.
Each shape keeps its texture on a layer of its own named after it
("Cube", "Sphere 2"...): info() lists it, fill() paints there.

Look / inspect
  Model3D.info()                 -> objects, face/vertex counts, bounds, texture size
  Model3D.faces(obj)             -> per face: index, normal, center, uv rect, direction
  Model3D.render{ width=256, height=256, yaw=-35, pitch=28, ortho=false,
                  shading=true, cutout=false, background="#2c2c34" } -> Image
      (use: emit_image(Model3D.render{}) ; or the view_model tool)
  Model3D.get() / Model3D.set(model, label)   -- raw mesh tables

Create
  Model3D.new{ x=16, y=16, z=16, open=true }  -- new 3D sprite: a box whose
      unfolded faces are the canvas (same as File > New > 3D Sprite)
  Model3D.add{ shape="Cube"|"Plane"|"Cylinder"|"Cone"|"Pyramid"|"Sphere",
               size={x,y,z}, at={x,y,z}, segments=8, name=, unwrap=true } -> object index

Edit  (obj = object index, default 1; faces = list of indices, a direction
       "top"|"bottom"|"front"|"back"|"left"|"right", or "all")
  Model3D.extrude{ object=, faces=, distance=4 }          -- along the face normal
  Model3D.move{ object=, faces= | verts= | (whole object), by={x,y,z} }
  Model3D.rotate{ object=, faces=|verts=, axis="Y"|{x,y,z}, degrees=, pivot={x,y,z} }
  Model3D.scale{ object=, faces=|verts=, by=2 | {x,y,z}, pivot={x,y,z} }
  Model3D.inset{ object=, faces=, thickness=2 }          -- each face gets an inner face
  Model3D.loopCut{ object=, face=, edge=1..4, cuts=1 }    -- quads only
  Model3D.subdivide{ object=, faces= }    -- each face -> quads around its center
  Model3D.merge{ object=, verts= | faces= } -> merged vertex   (at their center)
  Model3D.makeFace{ object=, verts={...}, unwrap=true } -> new face index
  Model3D.mirror{ object=, faces= | verts= | (whole object), axis="X", pivot= }
      (pivot: a number on that axis or {x,y,z}; default the selection's center)
  Model3D.delete{ object=, faces= }   (no faces: deletes the object)
  Model3D.flip{ object=, faces= }      Model3D.duplicate{ object=, faces=, by={x,y,z} }
  Model3D.separate{ object=, faces= } -> new object   Model3D.join{ objects={...} }
  Model3D.loopTool{ tool="bridge"|"circle"|"curve"|"flatten"|"relax"|"space",
                    object=, verts= | faces=, iterations=1 (relax), unwrap=true (bridge) }
      LoopTools: works on loops = the selected edges, or the outline of the
      given faces. bridge joins 2+ loops with faces (the given faces are removed,
      3+ loops loft); circle/curve/relax/space reshape each loop; flatten moves
      the vertices onto their best-fit plane.
  Model3D.unwrap{ gap=2 }    -- pixel-perfect UVs; painted pixels follow their faces
  Model3D.splitLayers()      -- shapes without a layer get one; their paint moves there

Paint (writes the texture on the active layer)
  Model3D.fill{ object=, faces=, color="#rrggbb" | Color }   -- on the shape's layer
  Model3D.uvRect(obj, face) -> {x, y, width, height}  (draw details there with app.useTool)

3D view (the window the user sees)
  Model3D.open{ dock=true }  Model3D.close()  Model3D.isOpen()
  Model3D.camera{ yaw=, pitch=, dist=, target={x,y,z}, ortho=, frame=true }  (no args: get)
  Model3D.select{ mode="edit", object=, faces={...} | verts={...}, message="..." }
  Model3D.say("status text shown in the 3D view")

Output
  Model3D.turntable{ frames=16, width=128, height=128, pitch=30, ortho=true }
      -> new animation sprite (the model's sprite stays the active one)
  Model3D.exportOBJ(path)    -- writes .obj, .mtl and the texture .png
]]

function A.help() return HELP end

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
local function sprite()
  local spr = app.sprite
  if not spr then error("Model3D: no active sprite (open one, or Model3D.new{})", 3) end
  return spr
end

local function load(spr)
  local m = Ed.loadModel(spr)
  return m
end

-- Saves the model in the sprite as one undo step; fn may change the sprite too
local function commit(spr, m, label, fn)
  local result
  app.transaction("3D " .. label, function()
    if fn then result = fn() end
    local p = spr.properties(PROP)
    p.mesh = core.serialize(m)
    p.rev = (tonumber(p.rev) or 0) + 1
  end)
  app.refresh()
  return result
end

local function object(m, i)
  i = i or 1
  local o = m.objects[i]
  if not o then error(string.format("Model3D: no object %s (the model has %d)", tostring(i), #m.objects), 3) end
  return o, i
end

local DIRS = { top = { 0, 1, 0 }, bottom = { 0, -1, 0 }, front = { 0, 0, 1 }, back = { 0, 0, -1 },
               right = { 1, 0, 0 }, left = { -1, 0, 0 } }

local function direction(nx, ny, nz)
  local best, bd = nil, 0.7
  for name, d in pairs(DIRS) do
    local dot = nx * d[1] + ny * d[2] + nz * d[3]
    if dot > bd then best, bd = name, dot end
  end
  return best
end

-- faces: nil/"all", a direction name, an index, or a list -> set
local function faceSet(o, faces)
  local set = {}
  if faces == nil or faces == "all" then
    for fi = 1, #o.faces do set[fi] = true end
  elseif type(faces) == "string" then
    local d = DIRS[faces]
    if not d then error("Model3D: faces must be indices, \"all\" or one of top/bottom/front/back/left/right", 3) end
    for fi, f in ipairs(o.faces) do
      local nx, ny, nz = core.faceNormal(o, f)
      if nx * d[1] + ny * d[2] + nz * d[3] > 0.7 then set[fi] = true end
    end
  elseif type(faces) == "number" then
    set[faces] = true
  else
    for _, fi in ipairs(faces) do set[fi] = true end
  end
  for fi in pairs(set) do
    if not o.faces[fi] then error("Model3D: no face " .. tostring(fi) .. " (object has " .. #o.faces .. ")", 3) end
  end
  return set
end

local function vertSet(o, t)
  if t.verts then
    local s = {}
    for _, vi in ipairs(t.verts) do
      if not o.verts[vi] then error("Model3D: no vertex " .. tostring(vi), 3) end
      s[vi] = true
    end
    return s
  elseif t.faces then
    return core.vertsOfFaces(o, faceSet(o, t.faces))
  end
  local s = {}
  for vi = 1, #o.verts do s[vi] = true end
  return s
end

local function centroid(o, vs)
  local x, y, z, n = 0, 0, 0, 0
  for vi in pairs(vs) do
    local v = o.verts[vi]
    x, y, z, n = x + v[1], y + v[2], z + v[3], n + 1
  end
  if n == 0 then return 0, 0, 0 end
  return x / n, y / n, z / n
end

local function vec3(v, name)
  if type(v) == "number" then return v, v, v end
  if type(v) ~= "table" then error("Model3D: " .. name .. " must be {x, y, z}", 3) end
  return v[1] or v.x or 0, v[2] or v.y or 0, v[3] or v.z or 0
end

local function toColor(c)
  if type(c) == "string" then
    local hex = c:gsub("^#", "")
    local r, g, b, a = tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16),
                       #hex >= 8 and tonumber(hex:sub(7, 8), 16) or 255
    if not (r and g and b) then error("Model3D: bad color " .. c, 3) end
    return Color { r = r, g = g, b = b, a = a }
  elseif type(c) == "table" and not c.red then
    return Color { r = c[1] or c.r or 0, g = c[2] or c.g or 0, b = c[3] or c.b or 0, a = c[4] or c.a or 255 }
  end
  return c or app.fgColor
end

local function summary(m, spr)
  local objs = {}
  for i, o in ipairs(m.objects) do
    local x0, y0, z0, x1, y1, z1 = core.bounds({ objects = { o } })
    objs[i] = { index = i, name = o.name, layer = o.layer, faces = #o.faces, verts = #o.verts,
                min = x0 and { x0, y0, z0 } or nil, max = x0 and { x1, y1, z1 } or nil }
  end
  return { objects = objs, texture = { width = spr.width, height = spr.height },
           view = Ed.isOpen() and (Ed.isDocked() and "docked" or "floating") or "closed" }
end

----------------------------------------------------------------------
-- Inspect
----------------------------------------------------------------------
function A.info()
  local spr = sprite()
  return summary(load(spr), spr)
end

function A.faces(oi)
  local spr = sprite()
  local o = object(load(spr), oi)
  local out = {}
  for fi, f in ipairs(o.faces) do
    local nx, ny, nz = core.faceNormal(o, f)
    local cx, cy, cz = core.faceCenter(o, f)
    local u0, v0, u1, v1 = math.huge, math.huge, -math.huge, -math.huge
    for _, uv in ipairs(f.uv) do
      u0, v0, u1, v1 = min(u0, uv[1]), min(v0, uv[2]), max(u1, uv[1]), max(v1, uv[2])
    end
    out[fi] = { index = fi, verts = #f.v, dir = direction(nx, ny, nz),
                normal = { floor(nx * 1000 + 0.5) / 1000, floor(ny * 1000 + 0.5) / 1000, floor(nz * 1000 + 0.5) / 1000 },
                center = { cx, cy, cz }, uv = { x = floor(u0), y = floor(v0), width = ceil(u1) - floor(u0), height = ceil(v1) - floor(v0) } }
  end
  return out
end

function A.uvRect(oi, fi)
  local f = A.faces(oi)[fi]
  if not f then error("Model3D: no face " .. tostring(fi), 2) end
  return f.uv
end

function A.get() return load(sprite()) end

function A.set(m, label)
  local spr = sprite()
  if type(m) ~= "table" or type(m.objects) ~= "table" then error("Model3D.set: expected { objects = {...} }", 2) end
  commit(spr, m, label or "Set Model")
  return summary(m, spr)
end

function A.render(t)
  t = t or {}
  local spr = sprite()
  local m = load(spr)
  local W, H = t.width or 256, t.height or 256
  local img = Ed.renderModel(spr, m, { width = W, height = H, yaw = t.yaw, pitch = t.pitch, ortho = t.ortho,
                                       shading = t.shading, cutout = t.cutout })
  if t.background ~= false then
    local bg = Image(img.width, img.height, ColorMode.RGB)
    bg:clear(toColor(t.background or "#2c2c34").rgbaPixel)
    bg:drawImage(img, Point(0, 0))
    img = bg
  end
  return img
end

----------------------------------------------------------------------
-- Create
----------------------------------------------------------------------
function A.new(t)
  t = t or {}
  local sx, sy, sz = max(1, floor(t.x or 16)), max(1, floor(t.y or 16)), max(1, floor(t.z or 16))
  local w, h = core.boxLayoutSize(sx, sy, sz)
  local spr = Sprite(w, h, t.colorMode or ColorMode.RGB)
  local p = spr.properties(PROP)
  p.sx, p.sy, p.sz = sx, sy, sz
  Ed.setupSprite(spr) -- the box is "Cube", on its own layer
  if t.open ~= false then A.open { dock = t.dock } end
  return spr
end

function A.add(t)
  t = t or {}
  local spr = sprite()
  local m = load(spr)
  local shape = t.shape or "Cube"
  local sx, sy, sz = vec3(t.size or 8, "size")
  local ax, ay, az = vec3(t.at or { 0, 0, 0 }, "at")
  local o = core.primitive(shape, sx, sy, sz, t.segments or 8, ax, az)
  if not o or #o.faces == 0 then error("Model3D.add: unknown shape " .. tostring(shape), 2) end
  if ay ~= 0 then for _, v in ipairs(o.verts) do v[2] = v[2] + ay end end
  o.name = t.name or shape
  m.objects[#m.objects + 1] = o
  local index = #m.objects
  commit(spr, m, "Add " .. shape, function()
    TL.giveNew(spr, m, { o }) -- a layer named after it ("Cube", "Cube 2"...)
    if t.unwrap ~= false then Ed.unwrapSprite(t.gap or 2, spr, m) end
  end)
  return index
end

----------------------------------------------------------------------
-- Edit
----------------------------------------------------------------------
function A.extrude(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local fs = faceSet(o, t.faces)
  local moved, nx, ny, nz = core.extrudeFaces(o, fs)
  local d = t.distance or 1
  for vi in pairs(moved) do
    local v = o.verts[vi]
    v[1], v[2], v[3] = v[1] + nx * d, v[2] + ny * d, v[3] + nz * d
  end
  commit(spr, m, "Extrude")
  return { faces = #o.faces, verts = #o.verts }
end

function A.move(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local dx, dy, dz = vec3(t.by, "by")
  for vi in pairs(vertSet(o, t)) do
    local v = o.verts[vi]
    v[1], v[2], v[3] = v[1] + dx, v[2] + dy, v[3] + dz
  end
  commit(spr, m, "Move")
  return true
end

function A.rotate(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local vs = vertSet(o, t)
  local ax, ay, az
  if type(t.axis) == "string" then
    local a = ({ X = { 1, 0, 0 }, Y = { 0, 1, 0 }, Z = { 0, 0, 1 } })[t.axis:upper()]
    if not a then error("Model3D.rotate: axis must be X, Y, Z or {x,y,z}", 2) end
    ax, ay, az = a[1], a[2], a[3]
  else
    ax, ay, az = vec3(t.axis or { 0, 1, 0 }, "axis")
  end
  local l = sqrt(ax * ax + ay * ay + az * az)
  ax, ay, az = ax / l, ay / l, az / l
  local px, py, pz
  if t.pivot then px, py, pz = vec3(t.pivot, "pivot") else px, py, pz = centroid(o, vs) end
  local ang = rad(t.degrees or 90)
  local c, s = cos(ang), sin(ang)
  for vi in pairs(vs) do
    local v = o.verts[vi]
    local x, y, z = v[1] - px, v[2] - py, v[3] - pz
    local d = ax * x + ay * y + az * z
    local cx, cy, cz = ay * z - az * y, az * x - ax * z, ax * y - ay * x
    v[1] = px + x * c + cx * s + ax * d * (1 - c)
    v[2] = py + y * c + cy * s + ay * d * (1 - c)
    v[3] = pz + z * c + cz * s + az * d * (1 - c)
  end
  commit(spr, m, "Rotate")
  return true
end

function A.scale(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local vs = vertSet(o, t)
  local fx, fy, fz = vec3(t.by or 2, "by")
  local px, py, pz
  if t.pivot then px, py, pz = vec3(t.pivot, "pivot") else px, py, pz = centroid(o, vs) end
  for vi in pairs(vs) do
    local v = o.verts[vi]
    v[1], v[2], v[3] = px + (v[1] - px) * fx, py + (v[2] - py) * fy, pz + (v[3] - pz) * fz
  end
  commit(spr, m, "Scale")
  return true
end

function A.loopCut(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local fi = t.face or 1
  if not o.faces[fi] then error("Model3D.loopCut: no face " .. tostring(fi), 2) end
  if #o.faces[fi].v ~= 4 then error("Model3D.loopCut: face " .. fi .. " is not a quad", 2) end
  if not core.loopCut(o, fi, t.edge or 1, t.cuts or 1) then error("Model3D.loopCut: nothing to cut", 2) end
  commit(spr, m, "Loop Cut")
  return { faces = #o.faces, verts = #o.verts }
end

function A.inset(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local rig = core.insetFaces(o, faceSet(o, t.faces))
  local used = rig.apply(t.thickness or t.distance or 1)
  if used <= 0 then error("Model3D.inset: the faces are too small to inset", 2) end
  commit(spr, m, "Inset")
  return { thickness = used, faces = #o.faces, verts = #o.verts }
end

function A.subdivide(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local newF = core.subdivideFaces(o, faceSet(o, t.faces))
  commit(spr, m, "Subdivide")
  return { faces = core.sortedKeys(newF), total = #o.faces }
end

function A.merge(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  if not t.verts and not t.faces then error("Model3D.merge: give verts= or faces=", 2) end
  local vi = core.mergeVerts(o, vertSet(o, t))
  if not vi then error("Model3D.merge: needs 2 or more vertices", 2) end
  commit(spr, m, "Merge")
  return vi
end

function A.makeFace(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  if not t.verts then error("Model3D.makeFace: give verts={...} (3 or more)", 2) end
  local fi, err = core.makeFace(o, vertSet(o, { verts = t.verts }))
  if not fi then error("Model3D.makeFace: " .. err, 2) end
  commit(spr, m, "Fill Face", function()
    if t.unwrap ~= false then Ed.unwrapSprite(t.gap or 2, spr, m) end
  end)
  return fi
end

function A.mirror(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local name = tostring(t.axis or "X"):upper()
  local axis = ({ X = 1, Y = 2, Z = 3 })[name]
  if not axis then error("Model3D.mirror: axis must be X, Y or Z", 2) end
  local vs = vertSet(o, t)
  local p
  if type(t.pivot) == "number" then p = t.pivot
  elseif t.pivot then p = ({ vec3(t.pivot, "pivot") })[axis]
  else p = ({ centroid(o, vs) })[axis] end
  core.mirrorVerts(o, vs, axis, p)
  commit(spr, m, "Mirror " .. name)
  return true
end

function A.loopTool(t)
  t = t or {}
  local LT = MODEL3D_LOOPTOOLS
  local name = tostring(t.tool or ""):lower()
  if type(LT[name]) ~= "function" or name == "loops" then
    error("Model3D.loopTool: tool must be one of " .. table.concat(LT.TOOLS, ", "), 2)
  end
  if not t.verts and not t.faces then error("Model3D.loopTool: give verts= or faces=", 2) end
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local res, err = LT[name](o, vertSet(o, t), { iterations = t.iterations })
  if not res then error("Model3D.loopTool: " .. err, 2) end
  commit(spr, m, "LoopTools " .. name, function()
    if name == "bridge" and t.unwrap ~= false then Ed.unwrapSprite(t.gap or 2, spr, m) end
  end)
  return { result = res, faces = #o.faces, verts = #o.verts }
end

function A.delete(t)
  local spr = sprite()
  local m = load(spr)
  local o, oi = object(m, t.object)
  local gone
  if t.faces then
    core.deleteFaces(o, faceSet(o, t.faces))
  else
    table.remove(m.objects, oi)
    gone = o.layer
  end
  commit(spr, m, "Delete", function()
    if gone then TL.dropUnused(spr, m, { gone }) end -- its texture layer goes too
  end)
  return summary(m, spr)
end

function A.flip(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  core.flipFaces(o, faceSet(o, t.faces))
  commit(spr, m, "Flip Normals")
  return true
end

function A.duplicate(t)
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local dx, dy, dz = vec3(t.by or { 0, 0, 0 }, "by")
  local result
  if t.faces then
    local newF, newV = core.duplicateFaces(o, faceSet(o, t.faces))
    for vi in pairs(newV) do local v = o.verts[vi]; v[1], v[2], v[3] = v[1] + dx, v[2] + dy, v[3] + dz end
    local list = {}
    for fi in pairs(newF) do list[#list + 1] = fi end
    table.sort(list)
    result = { faces = list }
  else
    local c = core.copyObject(o)
    for _, v in ipairs(c.verts) do v[1], v[2], v[3] = v[1] + dx, v[2] + dy, v[3] + dz end
    m.objects[#m.objects + 1] = c
    result = { object = #m.objects }
    -- the copy gets its own layer with the original's paint (and its own texture space)
    commit(spr, m, "Duplicate", function()
      TL.duplicate(spr, m, { { o, c } }, t.gap or 2)
      result.layer = c.layer
    end)
    return result
  end
  commit(spr, m, "Duplicate")
  return result
end

function A.separate(t)
  local spr = sprite()
  local m = load(spr)
  local _, oi = object(m, t.object)
  local ni = core.separate(m, oi, faceSet(m.objects[oi], t.faces))
  commit(spr, m, "Separate", function() TL.separate(spr, m, m.objects[oi], m.objects[ni]) end)
  return ni
end

function A.join(t)
  local spr = sprite()
  local m = load(spr)
  local list = t.objects or {}
  if #list < 2 then error("Model3D.join: give two or more object indices", 2) end
  for _, oi in ipairs(list) do object(m, oi) end
  local info = TL.beforeJoin(spr, m, list[1], list)
  local target = core.join(m, list[1], list)
  commit(spr, m, "Join", function() TL.afterJoin(spr, m, m.objects[target], info) end)
  return target
end

function A.splitLayers()
  local spr = sprite()
  local m = load(spr)
  local n = 0
  commit(spr, m, "Layer per Shape", function() n = TL.split(spr, m) end)
  return n
end

function A.unwrap(t)
  t = t or {}
  local spr = sprite()
  local m = load(spr)
  commit(spr, m, "Unwrap", function() Ed.unwrapSprite(t.gap or 2, spr, m) end)
  return { texture = { width = spr.width, height = spr.height } }
end

----------------------------------------------------------------------
-- Paint
----------------------------------------------------------------------
local function faceTexels(f, tw, th, fn)
  local uv = f.uv
  local n = #uv
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, p in ipairs(uv) do x0, y0, x1, y1 = min(x0, p[1]), min(y0, p[2]), max(x1, p[1]), max(y1, p[2]) end
  for ty = max(0, floor(y0)), min(th - 1, ceil(y1)) do
    for tx = max(0, floor(x0)), min(tw - 1, ceil(x1)) do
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

function A.fill(t)
  t = t or {}
  local spr = sprite()
  local m = load(spr)
  local o = object(m, t.object)
  local fs = faceSet(o, t.faces)
  -- the shape's own layer; t.layer is used only for shapes without one
  -- (or always, with t.forceLayer = true)
  local own = TL.of(spr, o)
  local layer = (t.forceLayer and t.layer) or own or t.layer or app.layer
  if not layer or not layer.isImage or layer.isTilemap or not layer.isEditable then
    error("Model3D.fill: layer " .. (layer and ('"' .. layer.name .. '"') or "(none)")
          .. " must be an editable image layer", 2)
  end
  local color = toColor(t.color)
  local mode = spr.colorMode
  local value = (mode == ColorMode.RGB and color.rgbaPixel) or (mode == ColorMode.GRAY and color.grayPixel) or color.index
  local frame = app.frame or spr.frames[1]
  local count = 0
  app.transaction("3D Fill", function()
    local cel = layer:cel(frame)
    local img = Image(spr.spec)
    if cel then img:drawImage(cel.image, cel.position) end
    for fi in pairs(fs) do
      faceTexels(o.faces[fi], spr.width, spr.height, function(x, y) img:drawPixel(x, y, value); count = count + 1 end)
    end
    if cel then cel.image = img; cel.position = Point(0, 0)
    else spr:newCel(layer, frame, img, Point(0, 0)) end
  end)
  app.refresh()
  return count
end

----------------------------------------------------------------------
-- 3D view
----------------------------------------------------------------------
function A.open(t)
  t = t or {}
  sprite()
  Ed.open { dock = t.dock }
  return Ed.isDocked() and "docked" or "floating"
end

function A.close() Ed.close(); return true end
function A.isOpen() return Ed.isOpen() end

function A.camera(t)
  if not t then return Ed.getCamera() end
  if not Ed.isOpen() then error("Model3D.camera: the 3D view is not open (Model3D.open{})", 2) end
  Ed.setCamera(t)
  return Ed.getCamera()
end

function A.select(t)
  if not Ed.isOpen() then error("Model3D.select: the 3D view is not open (Model3D.open{})", 2) end
  t = t or {}
  if t.faces and type(t.faces) ~= "table" then
    local spr = sprite()
    local o = object(load(spr), t.object)
    local list = {}
    for fi in pairs(faceSet(o, t.faces)) do list[#list + 1] = fi end
    table.sort(list)
    t.faces = list
  end
  if t.faces or t.verts then t.mode = t.mode or "edit" end
  Ed.setSelection(t)
  return true
end

function A.say(msg) Ed.say(msg) return true end

----------------------------------------------------------------------
-- Output
----------------------------------------------------------------------
-- Returns the new animation sprite; the model's sprite stays active
function A.turntable(t)
  local spr = sprite()
  local out = Ed.makeTurntable(spr, load(spr), t or {})
  app.sprite = spr
  return out
end

function A.exportOBJ(path)
  if type(path) ~= "string" or path == "" then error("Model3D.exportOBJ: give a file path", 2) end
  local spr = sprite()
  return Ed.writeOBJ(spr, load(spr), path)
end

return A
