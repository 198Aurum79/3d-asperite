----------------------------------------------------------------------
-- Model 3D: mesh core (no UI)
--
-- A model is a list of objects. Each object has vertices {x, y, z} and
-- polygon faces { v = {vertex indices, CCW seen from outside},
-- uv = {{u, v} per corner, in texture pixels} }. 1 world unit = 1
-- texture pixel, Y is up, the floor is y = 0. The texture is the sprite.
----------------------------------------------------------------------
local floor, ceil, sqrt, abs, min, max = math.floor, math.ceil, math.sqrt, math.abs, math.min, math.max
local sin, cos, pi = math.sin, math.cos, math.pi

local C = {}

function C.newModel() return { objects = {} } end
function C.newObject(name) return { name = name or "Object", verts = {}, faces = {} } end

function C.copyObject(o)
  local n = C.newObject(o.name)
  n.layer = o.layer
  for i, v in ipairs(o.verts) do n.verts[i] = { v[1], v[2], v[3] } end
  for i, f in ipairs(o.faces) do
    local nv, nuv = {}, {}
    for j = 1, #f.v do
      nv[j] = f.v[j]
      nuv[j] = { f.uv[j][1], f.uv[j][2] }
    end
    n.faces[i] = { v = nv, uv = nuv }
  end
  return n
end

function C.copyModel(m)
  local n = C.newModel()
  for i, o in ipairs(m.objects) do n.objects[i] = C.copyObject(o) end
  return n
end

-- Newell's method: works for any planar polygon
function C.faceNormal(o, f)
  local vs, idx = o.verts, f.v
  local n = #idx
  local nx, ny, nz = 0, 0, 0
  for i = 1, n do
    local a, b = vs[idx[i]], vs[idx[i % n + 1]]
    nx = nx + (a[2] - b[2]) * (a[3] + b[3])
    ny = ny + (a[3] - b[3]) * (a[1] + b[1])
    nz = nz + (a[1] - b[1]) * (a[2] + b[2])
  end
  local l = sqrt(nx * nx + ny * ny + nz * nz)
  if l < 1e-12 then return 0, 1, 0 end
  return nx / l, ny / l, nz / l
end

function C.faceCenter(o, f)
  local x, y, z = 0, 0, 0
  for _, vi in ipairs(f.v) do
    local p = o.verts[vi]
    x, y, z = x + p[1], y + p[2], z + p[3]
  end
  local n = #f.v
  return x / n, y / n, z / n
end

local function edgeKey(a, b)
  if a < b then return a * 1048576 + b end
  return b * 1048576 + a
end
C.edgeKey = edgeKey

----------------------------------------------------------------------
-- Serialization (stored in the sprite's user properties)
----------------------------------------------------------------------
local function num(x)
  local s = string.format("%.4f", x)
  s = s:gsub("0+$", "")
  s = s:gsub("%.$", "")
  if s == "-0" then s = "0" end
  return s
end

-- Names may hold spaces: whitespace, "%" and control characters are %XX
local function escName(s)
  return (tostring(s):gsub("[%%%s%c]", function(c) return string.format("%%%02X", c:byte()) end))
end
local function unescName(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

function C.serialize(m)
  local out = { "model3d 1" }
  for _, o in ipairs(m.objects) do
    out[#out + 1] = "o " .. escName(o.name)
    -- the layer that holds this object's texture
    if o.layer then out[#out + 1] = "l " .. escName(o.layer) end
    for _, v in ipairs(o.verts) do
      out[#out + 1] = "v " .. num(v[1]) .. " " .. num(v[2]) .. " " .. num(v[3])
    end
    for _, f in ipairs(o.faces) do
      local parts = { "f" }
      for j = 1, #f.v do
        parts[#parts + 1] = f.v[j] .. "/" .. num(f.uv[j][1]) .. "/" .. num(f.uv[j][2])
      end
      out[#out + 1] = table.concat(parts, " ")
    end
  end
  return table.concat(out, "\n")
end

function C.deserialize(s)
  local m, o = C.newModel(), nil
  local NUM = "([%-%d%.eE]+)"
  for line in s:gmatch("[^\n]+") do
    local tag = line:sub(1, 2)
    if tag == "o " then
      o = C.newObject(unescName(line:sub(3)))
      m.objects[#m.objects + 1] = o
    elseif tag == "l " and o then
      o.layer = unescName(line:sub(3))
    elseif tag == "v " and o then
      local x, y, z = line:match("^v " .. NUM .. " " .. NUM .. " " .. NUM)
      o.verts[#o.verts + 1] = { tonumber(x) or 0, tonumber(y) or 0, tonumber(z) or 0 }
    elseif tag == "f " and o then
      local f = { v = {}, uv = {} }
      for i, u, v in line:gmatch("(%d+)/" .. NUM .. "/" .. NUM) do
        f.v[#f.v + 1] = tonumber(i)
        f.uv[#f.uv + 1] = { tonumber(u) or 0, tonumber(v) or 0 }
      end
      if #f.v >= 3 then o.faces[#o.faces + 1] = f end
    end
  end
  return m
end

----------------------------------------------------------------------
-- Primitives
----------------------------------------------------------------------
-- Box layout size for a box sx * sy * sz (must match File > New 3D)
function C.boxLayoutSize(sx, sy, sz) return 2 * (sx + sz), sy + sz end

-- Box standing on y = y0, centered on (cx, cz). UVs: a pixel-perfect
-- unfolded layout at (uo, vo): a strip left|front|right|back with the top
-- above the front and the bottom above the back.
function C.box(sx, sy, sz, cx, cz, y0, uo, vo)
  local o = C.newObject("Cube")
  local x0, x1 = cx - sx / 2, cx + sx / 2
  local z0, z1 = cz - sz / 2, cz + sz / 2
  local y1 = y0 + sy
  o.verts = {
    { x0, y0, z0 }, { x1, y0, z0 }, { x1, y0, z1 }, { x0, y0, z1 },
    { x0, y1, z0 }, { x1, y1, z0 }, { x1, y1, z1 }, { x0, y1, z1 },
  }
  uo, vo = uo or 0, vo or 0
  local function uv(u, v) return { uo + u, vo + v } end
  local A, B = sz, sz + sy -- top and bottom v of the side strip
  o.faces = {
    { v = { 4, 3, 7, 8 }, uv = { uv(sz, B), uv(sz + sx, B), uv(sz + sx, A), uv(sz, A) } },                       -- front +Z
    { v = { 3, 2, 6, 7 }, uv = { uv(sz + sx, B), uv(2 * sz + sx, B), uv(2 * sz + sx, A), uv(sz + sx, A) } },     -- right +X
    { v = { 2, 1, 5, 6 }, uv = { uv(2 * sz + sx, B), uv(2 * sz + 2 * sx, B), uv(2 * sz + 2 * sx, A), uv(2 * sz + sx, A) } }, -- back -Z
    { v = { 1, 4, 8, 5 }, uv = { uv(0, B), uv(sz, B), uv(sz, A), uv(0, A) } },                                   -- left -X
    { v = { 8, 7, 6, 5 }, uv = { uv(sz, sz), uv(sz + sx, sz), uv(sz + sx, 0), uv(sz, 0) } },                     -- top +Y
    { v = { 1, 2, 3, 4 }, uv = { uv(2 * sz + sx, sz), uv(2 * sz + 2 * sx, sz), uv(2 * sz + 2 * sx, 0), uv(2 * sz + sx, 0) } }, -- bottom -Y
  }
  return o
end

-- Flat plane on y = 0 covering canvas rect (bx, by, bw, bh), textured 1:1
-- with that rect, centered on the origin.
function C.planeFromRect(bx, by, bw, bh)
  local o = C.newObject("Plane")
  local x0, x1, z0, z1 = -bw / 2, bw / 2, -bh / 2, bh / 2
  o.verts = { { x0, 0, z0 }, { x1, 0, z0 }, { x1, 0, z1 }, { x0, 0, z1 } }
  o.faces = { { v = { 4, 3, 2, 1 },
                uv = { { bx, by + bh }, { bx + bw, by + bh }, { bx + bw, by }, { bx, by } } } }
  return o
end

local function zeroUV(n) local t = {} for i = 1, n do t[i] = { 0, 0 } end return t end

local function addFace(o, idx) o.faces[#o.faces + 1] = { v = idx, uv = zeroUV(#idx) } end

-- Make every face point away from the object's center (convex shapes)
local function orientOutward(o)
  local cx, cy, cz, n = 0, 0, 0, #o.verts
  for _, v in ipairs(o.verts) do cx, cy, cz = cx + v[1], cy + v[2], cz + v[3] end
  cx, cy, cz = cx / n, cy / n, cz / n
  for _, f in ipairs(o.faces) do
    local nx, ny, nz = C.faceNormal(o, f)
    local fx, fy, fz = C.faceCenter(o, f)
    if nx * (fx - cx) + ny * (fy - cy) + nz * (fz - cz) < 0 then
      local rv, ruv = {}, {}
      for j = #f.v, 1, -1 do rv[#rv + 1] = f.v[j]; ruv[#ruv + 1] = f.uv[j] end
      f.v, f.uv = rv, ruv
    end
  end
end

-- Shapes other than the box get UVs from C.unwrap afterwards.
function C.primitive(kind, sx, sy, sz, segs, cx, cz)
  cx, cz = cx or 0, cz or 0
  segs = max(3, floor(segs or 8))
  local o
  if kind == "Cube" then
    o = C.box(sx, sy, sz, cx, cz, 0, 0, 0)
    for _, f in ipairs(o.faces) do f.uv = zeroUV(4) end
    return o
  elseif kind == "Plane" then
    o = C.newObject("Plane")
    o.verts = { { cx - sx / 2, 0, cz - sz / 2 }, { cx + sx / 2, 0, cz - sz / 2 },
                { cx + sx / 2, 0, cz + sz / 2 }, { cx - sx / 2, 0, cz + sz / 2 } }
    addFace(o, { 4, 3, 2, 1 })
    return o
  end
  o = C.newObject(kind)
  local rx, rz = sx / 2, sz / 2
  if kind == "Cylinder" or kind == "Cone" then
    for i = 0, segs - 1 do
      local a = 2 * pi * i / segs
      o.verts[#o.verts + 1] = { cx + rx * sin(a), 0, cz + rz * cos(a) }
    end
    local bottom = {}
    for i = segs, 1, -1 do bottom[#bottom + 1] = i end
    addFace(o, bottom)
    if kind == "Cylinder" then
      for i = 0, segs - 1 do
        local a = 2 * pi * i / segs
        o.verts[#o.verts + 1] = { cx + rx * sin(a), sy, cz + rz * cos(a) }
      end
      local top = {}
      for i = 1, segs do top[#top + 1] = segs + i end
      addFace(o, top)
      for i = 1, segs do
        local j = i % segs + 1
        addFace(o, { i, j, segs + j, segs + i })
      end
    else
      o.verts[#o.verts + 1] = { cx, sy, cz }
      local apex = #o.verts
      for i = 1, segs do addFace(o, { i, i % segs + 1, apex }) end
    end
  elseif kind == "Pyramid" then
    o.verts = { { cx - rx, 0, cz - rz }, { cx + rx, 0, cz - rz }, { cx + rx, 0, cz + rz },
                { cx - rx, 0, cz + rz }, { cx, sy, cz } }
    addFace(o, { 1, 2, 3, 4 })
    addFace(o, { 1, 2, 5 }); addFace(o, { 2, 3, 5 }); addFace(o, { 3, 4, 5 }); addFace(o, { 4, 1, 5 })
  elseif kind == "Sphere" then
    local rings = max(2, floor(segs / 2))
    local ry = sy / 2
    o.verts[1] = { cx, 0, cz } -- bottom pole
    for r = 1, rings - 1 do
      local t = pi * r / rings
      local y, rr = ry - ry * cos(t), sin(t)
      for i = 0, segs - 1 do
        local a = 2 * pi * i / segs
        o.verts[#o.verts + 1] = { cx + rx * rr * sin(a), y, cz + rz * rr * cos(a) }
      end
    end
    o.verts[#o.verts + 1] = { cx, sy, cz }
    local top = #o.verts
    local function ring(r, i) return 2 + (r - 1) * segs + (i - 1) % segs end
    for i = 1, segs do addFace(o, { 1, ring(1, i), ring(1, i + 1) }) end
    for r = 1, rings - 2 do
      for i = 1, segs do addFace(o, { ring(r, i), ring(r + 1, i), ring(r + 1, i + 1), ring(r, i + 1) }) end
    end
    for i = 1, segs do addFace(o, { ring(rings - 1, i), top, ring(rings - 1, i + 1) }) end
  end
  orientOutward(o)
  return o
end

----------------------------------------------------------------------
-- Pixel-perfect unwrap
--
-- Connected faces that share an edge and face the same way form one
-- island. Each island is projected flat on its own plane at 1 texel per
-- unit and packed into rows. Returns a list of { face, uv } with the new
-- UVs (not applied yet, so the caller can move painted pixels), plus the
-- texture size needed.
----------------------------------------------------------------------
function C.unwrap(m, gap, minW)
  gap = gap or 2
  local islands = {}
  for _, o in ipairs(m.objects) do
    local nf = #o.faces
    local parent, normals, edgeFace = {}, {}, {}
    for i = 1, nf do parent[i] = i; normals[i] = { C.faceNormal(o, o.faces[i]) } end
    local function find(i)
      while parent[i] ~= i do parent[i] = parent[parent[i]]; i = parent[i] end
      return i
    end
    for i, f in ipairs(o.faces) do
      local n = #f.v
      for j = 1, n do
        local k = edgeKey(f.v[j], f.v[j % n + 1])
        local other = edgeFace[k]
        if other then
          local a, b = normals[i], normals[other]
          if a[1] * b[1] + a[2] * b[2] + a[3] * b[3] > 0.9999 then parent[find(i)] = find(other) end
        else
          edgeFace[k] = i
        end
      end
    end
    local byRoot = {}
    for i = 1, nf do
      local r = find(i)
      local isl = byRoot[r]
      if not isl then
        isl = { obj = o, faces = {}, n = normals[r] }
        byRoot[r] = isl
        islands[#islands + 1] = isl
      end
      isl.faces[#isl.faces + 1] = o.faces[i]
    end
  end

  local maxW = 0
  for _, isl in ipairs(islands) do
    local nx, ny, nz = isl.n[1], isl.n[2], isl.n[3]
    local ux, uy, uz
    if abs(ny) > 0.999 then
      ux, uy, uz = 1, 0, 0
    else -- u = normalize(Y x n)
      ux, uy, uz = nz, 0, -nx
      local l = sqrt(ux * ux + uz * uz)
      ux, uz = ux / l, uz / l
    end
    -- v = -(n x u): "down" on the face, matching image rows
    local vx = -(ny * uz - nz * uy)
    local vy = -(nz * ux - nx * uz)
    local vz = -(nx * uy - ny * ux)
    local minU, minV, maxU, maxV = math.huge, math.huge, -math.huge, -math.huge
    isl.proj = {}
    for fi, f in ipairs(isl.faces) do
      local pr = {}
      for j, vi in ipairs(f.v) do
        local p = isl.obj.verts[vi]
        local pu = p[1] * ux + p[2] * uy + p[3] * uz
        local pv = p[1] * vx + p[2] * vy + p[3] * vz
        pr[j] = { pu, pv }
        minU, maxU = min(minU, pu), max(maxU, pu)
        minV, maxV = min(minV, pv), max(maxV, pv)
      end
      isl.proj[fi] = pr
    end
    isl.u0 = floor(minU + 1e-6)
    isl.v0 = floor(minV + 1e-6)
    isl.w = max(1, ceil(maxU - 1e-6) - isl.u0)
    isl.h = max(1, ceil(maxV - 1e-6) - isl.v0)
    maxW = max(maxW, isl.w)
  end

  table.sort(islands, function(a, b)
    if a.h ~= b.h then return a.h > b.h end
    return a.w > b.w
  end)
  -- aim for a roughly square texture, never narrower than the canvas
  local area = 0
  for _, isl in ipairs(islands) do area = area + (isl.w + gap) * (isl.h + gap) end
  local W = max(minW or 0, maxW + 2 * gap, ceil(sqrt(area) * 1.15) + gap)
  local x, y, rowH = gap, gap, 0
  for _, isl in ipairs(islands) do
    if x > gap and x + isl.w + gap > W then
      x, y, rowH = gap, y + rowH + gap, 0
    end
    isl.x, isl.y = x, y
    x = x + isl.w + gap
    rowH = max(rowH, isl.h)
  end
  local H = y + rowH + gap

  local result = {}
  for _, isl in ipairs(islands) do
    for fi, f in ipairs(isl.faces) do
      local uv = {}
      for j, p in ipairs(isl.proj[fi]) do
        uv[j] = { p[1] - isl.u0 + isl.x, p[2] - isl.v0 + isl.y }
      end
      result[#result + 1] = { face = f, uv = uv }
    end
  end
  return result, W, H
end

----------------------------------------------------------------------
-- Mesh operations (edit mode, on one object)
----------------------------------------------------------------------
function C.removeOrphans(o)
  local used = {}
  for _, f in ipairs(o.faces) do for _, vi in ipairs(f.v) do used[vi] = true end end
  local map, nv = {}, {}
  for i, v in ipairs(o.verts) do
    if used[i] then nv[#nv + 1] = v; map[i] = #nv end
  end
  for _, f in ipairs(o.faces) do for j, vi in ipairs(f.v) do f.v[j] = map[vi] end end
  o.verts = nv
  return map
end

function C.facesUsingVerts(o, vset, all)
  local fs = {}
  for fi, f in ipairs(o.faces) do
    local cnt = 0
    for _, vi in ipairs(f.v) do if vset[vi] then cnt = cnt + 1 end end
    if (all and cnt == #f.v) or (not all and cnt > 0) then fs[fi] = true end
  end
  return fs
end

function C.vertsOfFaces(o, fset)
  local vs = {}
  for fi in pairs(fset) do for _, vi in ipairs(o.faces[fi].v) do vs[vi] = true end end
  return vs
end

function C.deleteFaces(o, fset)
  local keep = {}
  for fi, f in ipairs(o.faces) do if not fset[fi] then keep[#keep + 1] = f end end
  o.faces = keep
  C.removeOrphans(o)
end

function C.flipFaces(o, fset)
  for fi in pairs(fset) do
    local f = o.faces[fi]
    local rv, ruv = {}, {}
    for j = #f.v, 1, -1 do rv[#rv + 1] = f.v[j]; ruv[#ruv + 1] = f.uv[j] end
    f.v, f.uv = rv, ruv
  end
end

-- Region extrude: selected faces move onto new vertices, side walls fill
-- the boundary. Returns the set of moved vertices and the average normal.
function C.extrudeFaces(o, fset)
  local count = {}
  for fi in pairs(fset) do
    local f = o.faces[fi]
    local n = #f.v
    for j = 1, n do
      local k = edgeKey(f.v[j], f.v[j % n + 1])
      count[k] = (count[k] or 0) + 1
    end
  end
  local map, moved = {}, {}
  local nx, ny, nz = 0, 0, 0
  local sides = {}
  local order = {}
  for fi in pairs(fset) do order[#order + 1] = fi end
  table.sort(order)
  for _, fi in ipairs(order) do
    local f = o.faces[fi]
    local a, b, c = C.faceNormal(o, f)
    nx, ny, nz = nx + a, ny + b, nz + c
    for _, vi in ipairs(f.v) do
      if not map[vi] then
        local p = o.verts[vi]
        o.verts[#o.verts + 1] = { p[1], p[2], p[3] }
        map[vi] = #o.verts
        moved[#o.verts] = true
      end
    end
  end
  for _, fi in ipairs(order) do
    local f = o.faces[fi]
    local n = #f.v
    for j = 1, n do
      local j2 = j % n + 1
      local a, b = f.v[j], f.v[j2]
      if count[edgeKey(a, b)] == 1 then
        local ua, ub = f.uv[j], f.uv[j2]
        sides[#sides + 1] = { v = { a, b, map[b], map[a] },
          uv = { { ua[1], ua[2] }, { ub[1], ub[2] }, { ub[1], ub[2] }, { ua[1], ua[2] } } }
      end
    end
    for j = 1, n do f.v[j] = map[f.v[j]] end
  end
  for _, s in ipairs(sides) do o.faces[#o.faces + 1] = s end
  local l = sqrt(nx * nx + ny * ny + nz * nz)
  if l > 1e-9 then nx, ny, nz = nx / l, ny / l, nz / l else nx, ny, nz = 0, 1, 0 end
  return moved, nx, ny, nz
end

-- Copies faces onto new vertices; returns the new face set and vertex set
function C.duplicateFaces(o, fset)
  local map, newF, newV = {}, {}, {}
  local order = {}
  for fi in pairs(fset) do order[#order + 1] = fi end
  table.sort(order)
  for _, fi in ipairs(order) do
    local f = o.faces[fi]
    local nf = { v = {}, uv = {} }
    for j, vi in ipairs(f.v) do
      if not map[vi] then
        local p = o.verts[vi]
        o.verts[#o.verts + 1] = { p[1], p[2], p[3] }
        map[vi] = #o.verts
        newV[#o.verts] = true
      end
      nf.v[j] = map[vi]
      nf.uv[j] = { f.uv[j][1], f.uv[j][2] }
    end
    o.faces[#o.faces + 1] = nf
    newF[#o.faces] = true
  end
  return newF, newV
end

function C.linkedFaces(o, startFi)
  local byVert = {}
  for fi, f in ipairs(o.faces) do
    for _, vi in ipairs(f.v) do
      byVert[vi] = byVert[vi] or {}
      table.insert(byVert[vi], fi)
    end
  end
  local seen, stack = { [startFi] = true }, { startFi }
  while #stack > 0 do
    local fi = table.remove(stack)
    for _, vi in ipairs(o.faces[fi].v) do
      for _, g in ipairs(byVert[vi]) do
        if not seen[g] then seen[g] = true; stack[#stack + 1] = g end
      end
    end
  end
  return seen
end

local function edgeFaceMap(o)
  local map = {}
  for fi, f in ipairs(o.faces) do
    local n = #f.v
    for j = 1, n do
      local k = edgeKey(f.v[j], f.v[j % n + 1])
      map[k] = map[k] or {}
      table.insert(map[k], { fi = fi, j = j })
    end
  end
  return map
end

-- Edge ring through quads starting at edge j of face fi.
-- Returns a list of { fi, j } (j = the edge that is cut, its opposite too).
function C.edgeRing(o, fi, j)
  local efm = edgeFaceMap(o)
  local ring, seen = {}, {}
  local function across(fi0, jj)
    local f = o.faces[fi0]
    local n = #f.v
    local list = efm[edgeKey(f.v[jj], f.v[jj % n + 1])]
    for _, e in ipairs(list) do if e.fi ~= fi0 then return e.fi, e.j end end
  end
  local function walk(cfi, cj, front)
    while cfi and not seen[cfi] do
      local f = o.faces[cfi]
      if #f.v ~= 4 then return end
      seen[cfi] = true
      if front then ring[#ring + 1] = { fi = cfi, j = cj } else table.insert(ring, 1, { fi = cfi, j = cj }) end
      local oj = (cj + 1) % 4 + 1
      local nfi, nj = across(cfi, oj)
      if not nfi then return end
      cfi, cj = nfi, nj
    end
  end
  if #o.faces[fi].v ~= 4 then return ring end
  walk(fi, j, true)
  local bfi, bj = across(fi, j)
  if bfi then walk(bfi, bj, false) end
  return ring
end

-- Loop cut with n evenly spaced cuts along the ring of edge j of face fi
function C.loopCut(o, fi, j, n)
  local ring = C.edgeRing(o, fi, j)
  if #ring == 0 then return false end
  n = max(1, floor(n))
  local cuts = {}
  local function cutsFor(a, b) -- n new vertices from a to b
    local k = edgeKey(a, b)
    local list = cuts[k]
    if not list then
      list = {}
      local lo, hi = min(a, b), max(a, b)
      local p, q = o.verts[lo], o.verts[hi]
      for i = 1, n do
        local t = i / (n + 1)
        o.verts[#o.verts + 1] = { p[1] + (q[1] - p[1]) * t, p[2] + (q[2] - p[2]) * t, p[3] + (q[3] - p[3]) * t }
        list[i] = #o.verts
      end
      cuts[k] = list
    end
    if a < b then return list end
    local r = {}
    for i = n, 1, -1 do r[#r + 1] = list[i] end
    return r
  end
  local function lerp(a, b, t) return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t } end
  local extra = {}
  for _, e in ipairs(ring) do
    local f = o.faces[e.fi]
    local q, uv = f.v, f.uv
    local i1, i2, i3, i4 = e.j, e.j % 4 + 1, (e.j + 1) % 4 + 1, (e.j + 2) % 4 + 1
    local P = { q[i1] }
    local Q = { q[i4] }
    local cp, cq = cutsFor(q[i1], q[i2]), cutsFor(q[i4], q[i3])
    for i = 1, n do P[#P + 1] = cp[i]; Q[#Q + 1] = cq[i] end
    P[#P + 1] = q[i2]; Q[#Q + 1] = q[i3]
    local subs = {}
    for k = 0, n do
      local t0, t1 = k / (n + 1), (k + 1) / (n + 1)
      subs[#subs + 1] = { v = { P[k + 1], P[k + 2], Q[k + 2], Q[k + 1] },
        uv = { lerp(uv[i1], uv[i2], t0), lerp(uv[i1], uv[i2], t1), lerp(uv[i4], uv[i3], t1), lerp(uv[i4], uv[i3], t0) } }
    end
    o.faces[e.fi] = subs[1]
    for k = 2, #subs do extra[#extra + 1] = subs[k] end
  end
  for _, f in ipairs(extra) do o.faces[#o.faces + 1] = f end
  return true
end

-- Moves the selected faces into a new object
function C.separate(m, oi, fset)
  local o = m.objects[oi]
  local n = C.newObject(o.name .. ".part")
  local map = {}
  for fi, f in ipairs(o.faces) do
    if fset[fi] then
      local nf = { v = {}, uv = {} }
      for j, vi in ipairs(f.v) do
        if not map[vi] then
          local p = o.verts[vi]
          n.verts[#n.verts + 1] = { p[1], p[2], p[3] }
          map[vi] = #n.verts
        end
        nf.v[j] = map[vi]
        nf.uv[j] = f.uv[j]
      end
      n.faces[#n.faces + 1] = nf
    end
  end
  C.deleteFaces(o, fset)
  m.objects[#m.objects + 1] = n
  return #m.objects
end

-- Merges objects (indices) into the target object
function C.join(m, target, others)
  local t = m.objects[target]
  local remove = {}
  for _, oi in ipairs(others) do
    if oi ~= target then
      local o = m.objects[oi]
      local base = #t.verts
      for _, v in ipairs(o.verts) do t.verts[#t.verts + 1] = { v[1], v[2], v[3] } end
      for _, f in ipairs(o.faces) do
        local nf = { v = {}, uv = {} }
        for j, vi in ipairs(f.v) do nf.v[j] = vi + base; nf.uv[j] = f.uv[j] end
        t.faces[#t.faces + 1] = nf
      end
      remove[oi] = true
    end
  end
  local keep, newTarget = {}, target
  for i, o in ipairs(m.objects) do
    if not remove[i] then
      keep[#keep + 1] = o
      if i == target then newTarget = #keep end
    end
  end
  m.objects = keep
  return newTarget
end

local function sortedKeys(set)
  local list = {}
  for k in pairs(set) do list[#list + 1] = k end
  table.sort(list)
  return list
end
C.sortedKeys = sortedKeys

-- Affine 3D -> UV map of a planar face (from its largest fan triangle)
function C.faceUVMap(o, f)
  local vs, idx = o.verts, f.v
  local A = vs[idx[1]]
  local best, ba = 2, -1
  for j = 2, #idx - 1 do
    local B, Cc = vs[idx[j]], vs[idx[j + 1]]
    local e1x, e1y, e1z = B[1] - A[1], B[2] - A[2], B[3] - A[3]
    local e2x, e2y, e2z = Cc[1] - A[1], Cc[2] - A[2], Cc[3] - A[3]
    local cx, cy, cz = e1y * e2z - e1z * e2y, e1z * e2x - e1x * e2z, e1x * e2y - e1y * e2x
    local a = cx * cx + cy * cy + cz * cz
    if a > ba then best, ba = j, a end
  end
  local B, Cc = vs[idx[best]], vs[idx[best + 1]]
  local ua, ub, uc = f.uv[1], f.uv[best], f.uv[best + 1]
  local e1x, e1y, e1z = B[1] - A[1], B[2] - A[2], B[3] - A[3]
  local e2x, e2y, e2z = Cc[1] - A[1], Cc[2] - A[2], Cc[3] - A[3]
  local d11 = e1x * e1x + e1y * e1y + e1z * e1z
  local d12 = e1x * e2x + e1y * e2y + e1z * e2z
  local d22 = e2x * e2x + e2y * e2y + e2z * e2z
  local den = d11 * d22 - d12 * d12
  return function(x, y, z)
    if den < 1e-12 then return ua[1], ua[2] end
    local px, py, pz = x - A[1], y - A[2], z - A[3]
    local d1 = px * e1x + py * e1y + pz * e1z
    local d2 = px * e2x + py * e2y + pz * e2z
    local l1 = (d22 * d1 - d12 * d2) / den
    local l2 = (d11 * d2 - d12 * d1) / den
    return ua[1] + (ub[1] - ua[1]) * l1 + (uc[1] - ua[1]) * l2,
           ua[2] + (ub[2] - ua[2]) * l1 + (uc[2] - ua[2]) * l2
  end
end

-- Individual inset: each face shrinks into an inner copy joined to its old
-- outline by a ring of quads. The UVs split the face's old texture area, so
-- painted pixels stay where they were. Returns a rig: rig.apply(t) sets the
-- thickness (clamped to rig.maxT, the most that fits); rig.inner = new verts.
function C.insetFaces(o, fset)
  local rig = { items = {}, maxT = math.huge, inner = {} }
  for _, fi in ipairs(sortedKeys(fset)) do
    local f = o.faces[fi]
    local n = #f.v
    local nx, ny, nz = C.faceNormal(o, f)
    local map = C.faceUVMap(o, f)
    local cx, cy, cz = C.faceCenter(o, f)
    local P = {}
    for j = 1, n do P[j] = o.verts[f.v[j]] end
    for j = 1, n do
      local a, b = P[j], P[j % n + 1]
      local ex, ey, ez = b[1] - a[1], b[2] - a[2], b[3] - a[3]
      local l = sqrt(ex * ex + ey * ey + ez * ez)
      if l > 1e-9 then
        local ix, iy, iz = (ny * ez - nz * ey) / l, (nz * ex - nx * ez) / l, (nx * ey - ny * ex) / l
        local d = (cx - a[1]) * ix + (cy - a[2]) * iy + (cz - a[3]) * iz
        if d > 0 then rig.maxT = min(rig.maxT, d * 0.98) end
      end
    end
    local items = {}
    for j = 1, n do
      local p, c, q = P[(j - 2) % n + 1], P[j], P[j % n + 1]
      local ax, ay, az = c[1] - p[1], c[2] - p[2], c[3] - p[3]
      local bx, by, bz = q[1] - c[1], q[2] - c[2], q[3] - c[3]
      local la, lb = sqrt(ax * ax + ay * ay + az * az), sqrt(bx * bx + by * by + bz * bz)
      if la > 1e-9 then ax, ay, az = ax / la, ay / la, az / la end
      if lb > 1e-9 then bx, by, bz = bx / lb, by / lb, bz / lb end
      -- inward in-plane normals of the two edges, then the miter between them
      local n1x, n1y, n1z = ny * az - nz * ay, nz * ax - nx * az, nx * ay - ny * ax
      local n2x, n2y, n2z = ny * bz - nz * by, nz * bx - nx * bz, nx * by - ny * bx
      local dot = n1x * n2x + n1y * n2y + n1z * n2z
      local mx, my, mz
      if 1 + dot < 1e-6 then mx, my, mz = n1x, n1y, n1z
      else
        local s = 1 / (1 + dot)
        mx, my, mz = (n1x + n2x) * s, (n1y + n2y) * s, (n1z + n2z) * s
      end
      o.verts[#o.verts + 1] = { c[1], c[2], c[3] }
      local u0, v0 = map(c[1], c[2], c[3])
      local u1, v1 = map(c[1] + mx, c[2] + my, c[3] + mz)
      items[j] = { vi = #o.verts, base = { c[1], c[2], c[3] }, dir = { mx, my, mz },
                   uv0 = { f.uv[j][1], f.uv[j][2] }, duv = { u1 - u0, v1 - v0 }, slots = {} }
      rig.inner[#o.verts] = true
    end
    local ov, ouv = f.v, f.uv
    for j = 1, n do
      local j2 = j % n + 1
      local s = { v = { ov[j], ov[j2], items[j2].vi, items[j].vi },
                  uv = { { ouv[j][1], ouv[j][2] }, { ouv[j2][1], ouv[j2][2] }, { 0, 0 }, { 0, 0 } } }
      table.insert(items[j2].slots, s.uv[3])
      table.insert(items[j].slots, s.uv[4])
      o.faces[#o.faces + 1] = s
    end
    local nv, nuv = {}, {}
    for j = 1, n do
      nv[j], nuv[j] = items[j].vi, { 0, 0 }
      table.insert(items[j].slots, nuv[j])
      rig.items[#rig.items + 1] = items[j]
    end
    f.v, f.uv = nv, nuv
  end
  if rig.maxT == math.huge then rig.maxT = 0 end
  function rig.apply(t)
    t = max(0, min(rig.maxT, t))
    for _, it in ipairs(rig.items) do
      local v = o.verts[it.vi]
      v[1], v[2], v[3] = it.base[1] + it.dir[1] * t, it.base[2] + it.dir[2] * t, it.base[3] + it.dir[3] * t
      local u, w = it.uv0[1] + it.duv[1] * t, it.uv0[2] + it.duv[2] * t
      for _, s in ipairs(it.slots) do s[1], s[2] = u, w end
    end
    return t
  end
  rig.apply(0)
  return rig
end

-- Splits each face into quads around its center (one per corner). Edge
-- midpoints are also added to the outlines of neighbouring faces, so the
-- surface stays closed. Returns the set of new faces.
function C.subdivideFaces(o, fset)
  local mids = {}
  local function mid(a, b)
    local k = edgeKey(a, b)
    local vi = mids[k]
    if not vi then
      local p, q = o.verts[a], o.verts[b]
      o.verts[#o.verts + 1] = { (p[1] + q[1]) / 2, (p[2] + q[2]) / 2, (p[3] + q[3]) / 2 }
      vi = #o.verts
      mids[k] = vi
    end
    return vi
  end
  local newF, extra = {}, {}
  for _, fi in ipairs(sortedKeys(fset)) do
    local f = o.faces[fi]
    local n = #f.v
    local cx, cy, cz = C.faceCenter(o, f)
    o.verts[#o.verts + 1] = { cx, cy, cz }
    local ci = #o.verts
    local cu, cv = 0, 0
    for j = 1, n do cu, cv = cu + f.uv[j][1], cv + f.uv[j][2] end
    cu, cv = cu / n, cv / n
    local M, MU = {}, {}
    for j = 1, n do
      local j2 = j % n + 1
      M[j] = mid(f.v[j], f.v[j2])
      MU[j] = { (f.uv[j][1] + f.uv[j2][1]) / 2, (f.uv[j][2] + f.uv[j2][2]) / 2 }
    end
    local subs = {}
    for j = 1, n do
      local jp = (j - 2) % n + 1
      subs[j] = { v = { f.v[j], M[j], ci, M[jp] },
                  uv = { { f.uv[j][1], f.uv[j][2] }, { MU[j][1], MU[j][2] }, { cu, cv }, { MU[jp][1], MU[jp][2] } } }
    end
    o.faces[fi] = subs[1]
    newF[fi] = true
    for j = 2, n do extra[#extra + 1] = subs[j] end
  end
  for fi, f in ipairs(o.faces) do
    if not fset[fi] then
      local n = #f.v
      local nv, nuv, changed = {}, {}, false
      for j = 1, n do
        local j2 = j % n + 1
        nv[#nv + 1], nuv[#nuv + 1] = f.v[j], f.uv[j]
        local mi = mids[edgeKey(f.v[j], f.v[j2])]
        if mi then
          nv[#nv + 1] = mi
          nuv[#nuv + 1] = { (f.uv[j][1] + f.uv[j2][1]) / 2, (f.uv[j][2] + f.uv[j2][2]) / 2 }
          changed = true
        end
      end
      if changed then f.v, f.uv = nv, nuv end
    end
  end
  for _, s in ipairs(extra) do
    o.faces[#o.faces + 1] = s
    newF[#o.faces] = true
  end
  return newF
end

-- Merges the vertices into one at their center. Faces that collapse are
-- removed. Returns the merged vertex's index (nil if fewer than 2 verts).
function C.mergeVerts(o, vset)
  local list = sortedKeys(vset)
  if #list < 2 then return nil end
  local x, y, z = 0, 0, 0
  for _, vi in ipairs(list) do
    local v = o.verts[vi]
    x, y, z = x + v[1], y + v[2], z + v[3]
  end
  local t = list[1]
  o.verts[t] = { x / #list, y / #list, z / #list }
  local keep = {}
  for _, f in ipairs(o.faces) do
    local nv, nuv = {}, {}
    for j, vi in ipairs(f.v) do
      local w = vset[vi] and t or vi
      if nv[#nv] ~= w then nv[#nv + 1] = w; nuv[#nuv + 1] = f.uv[j] end
    end
    while #nv > 1 and nv[#nv] == nv[1] do nv[#nv] = nil; nuv[#nuv] = nil end
    if #nv >= 3 then
      f.v, f.uv = nv, nuv
      keep[#keep + 1] = f
    end
  end
  o.faces = keep
  local map = C.removeOrphans(o)
  return map[t]
end

-- New face through the vertices (sorted around their center). It winds to
-- match neighbouring faces, else faces away from the object's center.
-- The new face has no UVs yet (unwrap after). Returns its index.
function C.makeFace(o, vset)
  local list = sortedKeys(vset)
  local n = #list
  if n < 3 then return nil, "Select 3 or more vertices to make a face" end
  local cx, cy, cz = 0, 0, 0
  for _, vi in ipairs(list) do
    local v = o.verts[vi]
    cx, cy, cz = cx + v[1], cy + v[2], cz + v[3]
  end
  cx, cy, cz = cx / n, cy / n, cz / n
  local Nx, Ny, Nz, bl = 0, 0, 0, 0
  for i = 1, n do
    local a = o.verts[list[i]]
    for j = i + 1, n do
      local b = o.verts[list[j]]
      local ax, ay, az = a[1] - cx, a[2] - cy, a[3] - cz
      local bx, by, bz = b[1] - cx, b[2] - cy, b[3] - cz
      local x, y, z = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
      local l = x * x + y * y + z * z
      if l > bl then Nx, Ny, Nz, bl = x, y, z, l end
    end
  end
  if bl < 1e-12 then return nil, "The vertices are in a line" end
  local l = sqrt(bl)
  Nx, Ny, Nz = Nx / l, Ny / l, Nz / l
  local p = o.verts[list[1]]
  local ux, uy, uz = p[1] - cx, p[2] - cy, p[3] - cz
  local d = ux * Nx + uy * Ny + uz * Nz
  ux, uy, uz = ux - Nx * d, uy - Ny * d, uz - Nz * d
  local wx, wy, wz = Ny * uz - Nz * uy, Nz * ux - Nx * uz, Nx * uy - Ny * ux
  local ang = {}
  for _, vi in ipairs(list) do
    local v = o.verts[vi]
    local x, y, z = v[1] - cx, v[2] - cy, v[3] - cz
    ang[vi] = math.atan(x * wx + y * wy + z * wz, x * ux + y * uy + z * uz)
  end
  table.sort(list, function(a, b) return ang[a] < ang[b] end)
  local directed = {}
  for _, f in ipairs(o.faces) do
    local m = #f.v
    for j = 1, m do directed[f.v[j] * 1048576 + f.v[j % m + 1]] = true end
  end
  local same, opp = 0, 0
  for k = 1, n do
    local a, b = list[k], list[k % n + 1]
    if directed[a * 1048576 + b] then same = same + 1 end
    if directed[b * 1048576 + a] then opp = opp + 1 end
  end
  local reverse
  if same ~= opp then
    reverse = same > opp
  else
    local ox, oy, oz = 0, 0, 0
    for _, v in ipairs(o.verts) do ox, oy, oz = ox + v[1], oy + v[2], oz + v[3] end
    local nv = #o.verts
    ox, oy, oz = ox / nv, oy / nv, oz / nv
    reverse = Nx * (cx - ox) + Ny * (cy - oy) + Nz * (cz - oz) < 0
  end
  if reverse then
    local r = {}
    for k = n, 1, -1 do r[#r + 1] = list[k] end
    list = r
  end
  addFace(o, list)
  return #o.faces
end

-- Mirrors vertices across the plane axis = p (axis 1/2/3 = X/Y/Z). Faces
-- that are wholly mirrored are flipped so they still face outward.
function C.mirrorVerts(o, vset, axis, p)
  for vi in pairs(vset) do
    local v = o.verts[vi]
    v[axis] = 2 * p - v[axis]
  end
  C.flipFaces(o, C.facesUsingVerts(o, vset, true))
end

function C.bounds(m, onlyObjs)
  local x0, y0, z0, x1, y1, z1 = math.huge, math.huge, math.huge, -math.huge, -math.huge, -math.huge
  for oi, o in ipairs(m.objects) do
    if not onlyObjs or onlyObjs[oi] then
      for _, v in ipairs(o.verts) do
        x0, y0, z0 = min(x0, v[1]), min(y0, v[2]), min(z0, v[3])
        x1, y1, z1 = max(x1, v[1]), max(y1, v[2]), max(z1, v[3])
      end
    end
  end
  if x0 > x1 then return nil end
  return x0, y0, z0, x1, y1, z1
end

----------------------------------------------------------------------
-- PNG writer (stored deflate blocks): exports without Aseprite's save
-- path, which can stop on a prompt in the UI
----------------------------------------------------------------------
local crcTable
local function crc32(s)
  if not crcTable then
    crcTable = {}
    for i = 0, 255 do
      local c = i
      for _ = 1, 8 do
        if c & 1 == 1 then c = 0xEDB88320 ~ (c >> 1) else c = c >> 1 end
      end
      crcTable[i] = c
    end
  end
  local crc = 0xFFFFFFFF
  for i = 1, #s do crc = crcTable[(crc ~ s:byte(i)) & 0xFF] ~ (crc >> 8) end
  return crc ~ 0xFFFFFFFF
end

local function adler32(s)
  local a, b = 1, 0
  for i = 1, #s do
    a = (a + s:byte(i)) % 65521
    b = (b + a) % 65521
  end
  return (b << 16) | a
end

local function pngChunk(kind, data)
  return string.pack(">I4", #data) .. kind .. data .. string.pack(">I4", crc32(kind .. data))
end

-- rgba: w*h*4 bytes (Image.bytes of an RGB image)
function C.encodePNG(w, h, rgba)
  local rows, stride = {}, w * 4
  for y = 0, h - 1 do rows[#rows + 1] = "\0" .. rgba:sub(y * stride + 1, (y + 1) * stride) end
  local raw = table.concat(rows)
  local blocks, n, pos = {}, #raw, 1
  repeat
    local len = min(65535, n - pos + 1)
    local final = (pos + len > n) and 1 or 0
    blocks[#blocks + 1] = string.char(final) .. string.pack("<I2I2", len, (~len) & 0xFFFF) .. raw:sub(pos, pos + len - 1)
    pos = pos + len
  until pos > n
  local zdata = "\x78\x01" .. table.concat(blocks) .. string.pack(">I4", adler32(raw))
  return "\x89PNG\r\n\26\n"
    .. pngChunk("IHDR", string.pack(">I4I4BBBBB", w, h, 8, 6, 0, 0, 0))
    .. pngChunk("IDAT", zdata)
    .. pngChunk("IEND", "")
end

----------------------------------------------------------------------
-- OBJ export
----------------------------------------------------------------------
function C.toOBJ(m, tw, th, mtlName)
  local out = { "# Exported by Model 3D for Aseprite (1 unit = 1 texture pixel)" }
  if mtlName then out[#out + 1] = "mtllib " .. mtlName end
  local vBase, tBase = 0, 0
  for _, o in ipairs(m.objects) do
    out[#out + 1] = "o " .. (o.name:gsub("%s", "_"))
    for _, v in ipairs(o.verts) do out[#out + 1] = "v " .. num(v[1]) .. " " .. num(v[2]) .. " " .. num(v[3]) end
    local tcount = 0
    for _, f in ipairs(o.faces) do
      for _, uv in ipairs(f.uv) do
        out[#out + 1] = "vt " .. num(uv[1] / tw) .. " " .. num(1 - uv[2] / th)
        tcount = tcount + 1
      end
    end
    if mtlName then out[#out + 1] = "usemtl texture" end
    local t = tBase
    for _, f in ipairs(o.faces) do
      local parts = { "f" }
      for j, vi in ipairs(f.v) do
        t = t + 1
        parts[#parts + 1] = (vi + vBase) .. "/" .. t
      end
      out[#out + 1] = table.concat(parts, " ")
    end
    vBase = vBase + #o.verts
    tBase = tBase + tcount
  end
  return table.concat(out, "\n") .. "\n"
end

return C
