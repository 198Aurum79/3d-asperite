----------------------------------------------------------------------
-- Model 3D: LoopTools (like Blender's LoopTools add-on), no UI
--
-- Works on loops of vertices: the selected edges, or the outline of the
-- selected faces. Every tool takes (object, vertex set, opts) and returns
-- a result, or nil and a message.
--   bridge   joins two or more loops with faces (selected faces between
--            them are removed first; more than two loops = loft)
--   circle   makes each loop a circle
--   curve    smooths each loop into a curve, evenly spaced
--   flatten  moves the selection onto its best-fit plane
--   relax    smooths each loop, keeping its size (opts.iterations)
--   space    evens out the spacing along each loop
-- New faces (bridge) have no UVs yet: unwrap after.
----------------------------------------------------------------------
local sqrt, abs, cos, sin, pi, huge = math.sqrt, math.abs, math.cos, math.sin, math.pi, math.huge
local min, max = math.min, math.max

local core = MODEL3D_CORE
local LT = {}

local function key(a, b)
  if a < b then return a * 1048576 + b end
  return b * 1048576 + a
end

-- Ordered loops { verts = {...}, closed = bool } from a vertex set, and the
-- set of faces that are wholly selected
function LT.loops(o, vset)
  local fsel = core.facesUsingVerts(o, vset, true)
  local edges = {}
  if next(fsel) then
    local count = {}
    for fi in pairs(fsel) do
      local f = o.faces[fi]
      local n = #f.v
      for j = 1, n do
        local a, b = f.v[j], f.v[j % n + 1]
        local k = key(a, b)
        count[k] = (count[k] or 0) + 1
        edges[k] = { a, b }
      end
    end
    for k, c in pairs(count) do if c > 1 then edges[k] = nil end end -- inner edges
  else
    for _, f in ipairs(o.faces) do
      local n = #f.v
      for j = 1, n do
        local a, b = f.v[j], f.v[j % n + 1]
        if vset[a] and vset[b] then edges[key(a, b)] = { a, b } end
      end
    end
  end
  local adj = {}
  for _, e in pairs(edges) do
    local a, b = e[1], e[2]
    adj[a] = adj[a] or {}
    adj[b] = adj[b] or {}
    table.insert(adj[a], b)
    table.insert(adj[b], a)
  end
  for _, list in pairs(adj) do table.sort(list) end
  local verts = core.sortedKeys(adj)
  local seen, loops = {}, {}
  local function walk(start)
    local path = { start }
    seen[start] = true
    local cur = start
    while true do
      local nxt
      for _, nb in ipairs(adj[cur]) do if not seen[nb] then nxt = nb; break end end
      if not nxt then break end
      path[#path + 1] = nxt
      seen[nxt] = true
      cur = nxt
    end
    local closed = false
    if #path > 2 then
      for _, nb in ipairs(adj[cur]) do if nb == start then closed = true end end
    end
    return { verts = path, closed = closed }
  end
  -- open paths start at an end; what is left are closed loops
  for _, v in ipairs(verts) do if not seen[v] and #adj[v] == 1 then loops[#loops + 1] = walk(v) end end
  for _, v in ipairs(verts) do if not seen[v] then loops[#loops + 1] = walk(v) end end
  return loops, fsel
end

----------------------------------------------------------------------
-- Geometry helpers
----------------------------------------------------------------------
local function centerOf(o, list)
  local x, y, z = 0, 0, 0
  for _, vi in ipairs(list) do
    local v = o.verts[vi]
    x, y, z = x + v[1], y + v[2], z + v[3]
  end
  local n = #list
  return x / n, y / n, z / n
end

local function normalize(x, y, z)
  local l = sqrt(x * x + y * y + z * z)
  if l < 1e-12 then return nil end
  return x / l, y / l, z / l
end

-- Plane normal of an ordered loop (Newell); falls back to the largest cross
-- product around the center for unordered or straight-ish point sets
local function planeNormal(o, list, cx, cy, cz)
  local nx, ny, nz = 0, 0, 0
  local n = #list
  for i = 1, n do
    local a, b = o.verts[list[i]], o.verts[list[i % n + 1]]
    nx = nx + (a[2] - b[2]) * (a[3] + b[3])
    ny = ny + (a[3] - b[3]) * (a[1] + b[1])
    nz = nz + (a[1] - b[1]) * (a[2] + b[2])
  end
  local x, y, z = normalize(nx, ny, nz)
  if x then return x, y, z end
  local bl = 0
  for i = 1, n do
    local a = o.verts[list[i]]
    for j = i + 1, n do
      local b = o.verts[list[j]]
      local ax, ay, az = a[1] - cx, a[2] - cy, a[3] - cz
      local bx, by, bz = b[1] - cx, b[2] - cy, b[3] - cz
      local px, py, pz = ay * bz - az * by, az * bx - ax * bz, ax * by - ay * bx
      local l = px * px + py * py + pz * pz
      if l > bl then bl, x, y, z = l, px, py, pz end
    end
  end
  if not x then return nil end
  return normalize(x, y, z)
end

local function positions(o, list)
  local P = {}
  for i, vi in ipairs(list) do
    local v = o.verts[vi]
    P[i] = { v[1], v[2], v[3] }
  end
  return P
end

local function dist(a, b) return sqrt((a[1] - b[1]) ^ 2 + (a[2] - b[2]) ^ 2 + (a[3] - b[3]) ^ 2) end

-- n points evenly spaced along a polyline (closed: back to the start too);
-- the first point stays put, and the last one too when open
local function resample(P, closed, n)
  local pts = {}
  for i, p in ipairs(P) do pts[i] = p end
  if closed then pts[#pts + 1] = P[1] end
  local cum = { 0 }
  for i = 2, #pts do cum[i] = cum[i - 1] + dist(pts[i - 1], pts[i]) end
  local total = cum[#cum]
  local out = {}
  if total < 1e-12 then
    for i = 1, n do out[i] = { P[1][1], P[1][2], P[1][3] } end
    return out
  end
  local seg = 1
  for k = 1, n do
    local t = closed and (k - 1) / n * total or (k - 1) / max(1, n - 1) * total
    while seg < #pts - 1 and cum[seg + 1] < t do seg = seg + 1 end
    local a, b = pts[seg], pts[seg + 1]
    local len = cum[seg + 1] - cum[seg]
    local f = len > 1e-12 and (t - cum[seg]) / len or 0
    out[k] = { a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f, a[3] + (b[3] - a[3]) * f }
  end
  return out
end

local function setPositions(o, list, P)
  for i, vi in ipairs(list) do
    local v = o.verts[vi]
    v[1], v[2], v[3] = P[i][1], P[i][2], P[i][3]
  end
end

local function needLoops(o, vset)
  local loops, fsel = LT.loops(o, vset)
  if #loops == 0 then return nil, "Select a loop of edges, or faces (their outline is used)" end
  return loops, fsel
end

----------------------------------------------------------------------
-- Tools
----------------------------------------------------------------------
function LT.circle(o, vset)
  local loops, err = needLoops(o, vset)
  if not loops then return nil, err end
  local done = 0
  for _, L in ipairs(loops) do
    local list = L.verts
    local n = #list
    if n >= 3 then
      local cx, cy, cz = centerOf(o, list)
      local nx, ny, nz = planeNormal(o, list, cx, cy, cz)
      if nx then
        local p = o.verts[list[1]]
        local ux, uy, uz = p[1] - cx, p[2] - cy, p[3] - cz
        local d = ux * nx + uy * ny + uz * nz
        ux, uy, uz = normalize(ux - nx * d, uy - ny * d, uz - nz * d)
        if ux then
          local wx, wy, wz = ny * uz - nz * uy, nz * ux - nx * uz, nx * uy - ny * ux
          local r = 0
          for _, vi in ipairs(list) do
            local v = o.verts[vi]
            local x, y, z = v[1] - cx, v[2] - cy, v[3] - cz
            local a, b = x * ux + y * uy + z * uz, x * wx + y * wy + z * wz
            r = r + sqrt(a * a + b * b)
          end
          r = r / n
          for i, vi in ipairs(list) do
            local ang = 2 * pi * (i - 1) / n
            local c, s = cos(ang) * r, sin(ang) * r
            local v = o.verts[vi]
            v[1], v[2], v[3] = cx + ux * c + wx * s, cy + uy * c + wy * s, cz + uz * c + wz * s
          end
          done = done + 1
        end
      end
    end
  end
  if done == 0 then return nil, "Circle needs a loop of 3 or more vertices" end
  return done
end

function LT.flatten(o, vset)
  local list = core.sortedKeys(vset)
  if #list < 3 then return nil, "Flatten needs 3 or more vertices" end
  local cx, cy, cz = centerOf(o, list)
  local nx, ny, nz = 0, 0, 0
  local fsel = core.facesUsingVerts(o, vset, true)
  for fi in pairs(fsel) do
    local a, b, c = core.faceNormal(o, o.faces[fi])
    nx, ny, nz = nx + a, ny + b, nz + c
  end
  nx, ny, nz = normalize(nx, ny, nz)
  if not nx then
    local loops = LT.loops(o, vset)
    if loops[1] and #loops[1].verts >= 3 then
      nx, ny, nz = planeNormal(o, loops[1].verts, centerOf(o, loops[1].verts))
    end
  end
  if not nx then nx, ny, nz = planeNormal(o, list, cx, cy, cz) end
  if not nx then return nil, "The vertices are in a line" end
  for _, vi in ipairs(list) do
    local v = o.verts[vi]
    local d = (v[1] - cx) * nx + (v[2] - cy) * ny + (v[3] - cz) * nz
    v[1], v[2], v[3] = v[1] - nx * d, v[2] - ny * d, v[3] - nz * d
  end
  return #list
end

function LT.relax(o, vset, opts)
  local loops, err = needLoops(o, vset)
  if not loops then return nil, err end
  local iterations = max(1, min(100, math.floor((opts and opts.iterations) or 1)))
  for _, L in ipairs(loops) do
    local list, n = L.verts, #L.verts
    if n >= 3 then
      local P = positions(o, list)
      local cx, cy, cz = centerOf(o, list)
      local r0 = 0
      for _, p in ipairs(P) do r0 = r0 + sqrt((p[1] - cx) ^ 2 + (p[2] - cy) ^ 2 + (p[3] - cz) ^ 2) end
      for _ = 1, iterations do
        local Q = {}
        for i = 1, n do
          local p = P[i]
          local ip, inx = i - 1, i + 1
          if L.closed then ip, inx = (i - 2) % n + 1, i % n + 1 end
          if ip < 1 or inx > n then
            Q[i] = p -- ends of an open loop stay put
          else
            local a, b = P[ip], P[inx]
            Q[i] = { p[1] + ((a[1] + b[1]) / 2 - p[1]) * 0.5, p[2] + ((a[2] + b[2]) / 2 - p[2]) * 0.5,
                     p[3] + ((a[3] + b[3]) / 2 - p[3]) * 0.5 }
          end
        end
        P = Q
      end
      if L.closed then
        -- smoothing shrinks a closed loop: scale it back to its old size
        local qx, qy, qz = 0, 0, 0
        for _, p in ipairs(P) do qx, qy, qz = qx + p[1], qy + p[2], qz + p[3] end
        qx, qy, qz = qx / n, qy / n, qz / n
        local r1 = 0
        for _, p in ipairs(P) do r1 = r1 + sqrt((p[1] - qx) ^ 2 + (p[2] - qy) ^ 2 + (p[3] - qz) ^ 2) end
        local s = r1 > 1e-9 and r0 / r1 or 1
        for _, p in ipairs(P) do
          p[1], p[2], p[3] = qx + (p[1] - qx) * s, qy + (p[2] - qy) * s, qz + (p[3] - qz) * s
        end
      end
      setPositions(o, list, P)
    end
  end
  return #loops
end

function LT.space(o, vset)
  local loops, err = needLoops(o, vset)
  if not loops then return nil, err end
  for _, L in ipairs(loops) do
    if #L.verts >= 3 then
      setPositions(o, L.verts, resample(positions(o, L.verts), L.closed, #L.verts))
    end
  end
  return #loops
end

-- Catmull-Rom through the points, sampled densely
local function catmullRom(P, closed, steps)
  local n = #P
  local function at(i)
    if closed then return P[(i - 1) % n + 1] end
    if i < 1 then -- mirror past the ends
      local a, b = P[1], P[2]
      return { 2 * a[1] - b[1], 2 * a[2] - b[2], 2 * a[3] - b[3] }
    elseif i > n then
      local a, b = P[n], P[n - 1]
      return { 2 * a[1] - b[1], 2 * a[2] - b[2], 2 * a[3] - b[3] }
    end
    return P[i]
  end
  local out = {}
  local last = closed and n or n - 1
  for i = 1, last do
    local p0, p1, p2, p3 = at(i - 1), at(i), at(i + 1), at(i + 2)
    for s = 0, steps - 1 do
      local t = s / steps
      local t2, t3 = t * t, t * t * t
      local q = {}
      for k = 1, 3 do
        q[k] = 0.5 * (2 * p1[k] + (-p0[k] + p2[k]) * t + (2 * p0[k] - 5 * p1[k] + 4 * p2[k] - p3[k]) * t2
                      + (-p0[k] + 3 * p1[k] - 3 * p2[k] + p3[k]) * t3)
      end
      out[#out + 1] = q
    end
  end
  if not closed then out[#out + 1] = { P[n][1], P[n][2], P[n][3] } end
  return out
end

function LT.curve(o, vset)
  local loops, err = needLoops(o, vset)
  if not loops then return nil, err end
  for _, L in ipairs(loops) do
    local n = #L.verts
    if n >= 3 then
      local dense = catmullRom(positions(o, L.verts), L.closed, 12)
      setPositions(o, L.verts, resample(dense, L.closed, n))
    end
  end
  return #loops
end

-- Rotation/direction of loop B that best matches loop A (around their centers)
local function align(o, A, B, closed)
  local n = #A
  local ca = { centerOf(o, A) }
  local cb = { centerOf(o, B) }
  local best, bestErr = B, huge
  for dir = 1, 2 do
    local base = B
    if dir == 2 then
      base = {}
      for i = n, 1, -1 do base[#base + 1] = B[i] end
    end
    for shift = 0, (closed and n - 1 or 0) do
      local e = 0
      for i = 1, n do
        local a = o.verts[A[i]]
        local b = o.verts[base[(i - 1 + shift) % n + 1]]
        e = e + ((a[1] - ca[1]) - (b[1] - cb[1])) ^ 2 + ((a[2] - ca[2]) - (b[2] - cb[2])) ^ 2
              + ((a[3] - ca[3]) - (b[3] - cb[3])) ^ 2
      end
      if e < bestErr then
        bestErr = e
        best = {}
        for i = 1, n do best[i] = base[(i - 1 + shift) % n + 1] end
      end
    end
  end
  return best
end

function LT.bridge(o, vset)
  local loops, fsel = needLoops(o, vset)
  if not loops then return nil, fsel end
  if #loops < 2 then return nil, "Bridge needs two loops (two edge loops, or two faces)" end
  local n, closed = #loops[1].verts, loops[1].closed
  for _, L in ipairs(loops) do
    if #L.verts ~= n then return nil, "Bridge needs loops with the same number of vertices" end
    if L.closed ~= closed then return nil, "Bridge needs loops that are all closed or all open" end
  end
  if n < 2 then return nil, "The loops are too small to bridge" end
  -- order the loops along the line through their centers (more than 2 = loft)
  local centers = {}
  for i, L in ipairs(loops) do centers[i] = { centerOf(o, L.verts) } end
  local da, db, dd = 1, 2, -1
  for i = 1, #centers do
    for j = i + 1, #centers do
      local d = dist(centers[i], centers[j])
      if d > dd then da, db, dd = i, j, d end
    end
  end
  local dx, dy, dz = centers[db][1] - centers[da][1], centers[db][2] - centers[da][2], centers[db][3] - centers[da][3]
  local order = {}
  for i = 1, #loops do order[i] = i end
  table.sort(order, function(a, b)
    local pa, pb = centers[a], centers[b]
    return pa[1] * dx + pa[2] * dy + pa[3] * dz < pb[1] * dx + pb[2] * dy + pb[3] * dz
  end)
  -- the selected faces between the loops go (Blender does the same)
  if next(fsel) then
    local keep = {}
    for fi, f in ipairs(o.faces) do if not fsel[fi] then keep[#keep + 1] = f end end
    o.faces = keep
  end
  local directed = {}
  for _, f in ipairs(o.faces) do
    local m = #f.v
    for j = 1, m do directed[f.v[j] * 1048576 + f.v[j % m + 1]] = true end
  end
  local ox, oy, oz = 0, 0, 0
  for _, v in ipairs(o.verts) do ox, oy, oz = ox + v[1], oy + v[2], oz + v[3] end
  ox, oy, oz = ox / #o.verts, oy / #o.verts, oz / #o.verts
  local made = 0
  local A = loops[order[1]].verts
  for k = 2, #order do
    local B = align(o, A, loops[order[k]].verts, closed)
    local segs = closed and n or n - 1
    -- wind the new faces to match the faces already on the loops
    local votes = 0
    for i = 1, segs do
      local i2 = i % n + 1
      if directed[A[i] * 1048576 + A[i2]] then votes = votes + 1 end
      if directed[A[i2] * 1048576 + A[i]] then votes = votes - 1 end
      if directed[B[i2] * 1048576 + B[i]] then votes = votes + 1 end
      if directed[B[i] * 1048576 + B[i2]] then votes = votes - 1 end
    end
    local flip
    if votes ~= 0 then
      flip = votes > 0
    else
      -- no neighbours: face away from the object's center
      local a, b, c = o.verts[A[1]], o.verts[A[2]], o.verts[B[1]]
      local e1x, e1y, e1z = b[1] - a[1], b[2] - a[2], b[3] - a[3]
      local e2x, e2y, e2z = c[1] - a[1], c[2] - a[2], c[3] - a[3]
      local nx, ny, nz = e1y * e2z - e1z * e2y, e1z * e2x - e1x * e2z, e1x * e2y - e1y * e2x
      -- quad (A1, A2, B2, B1) has normal e1 x e2
      flip = (nx * (a[1] - ox) + ny * (a[2] - oy) + nz * (a[3] - oz)) < 0
    end
    for i = 1, segs do
      local i2 = i % n + 1
      local q = flip and { A[i2], A[i], B[i], B[i2] } or { A[i], A[i2], B[i2], B[i] }
      o.faces[#o.faces + 1] = { v = q, uv = { { 0, 0 }, { 0, 0 }, { 0, 0 }, { 0, 0 } } }
      made = made + 1
    end
    A = B
  end
  core.removeOrphans(o)
  return made
end

LT.TOOLS = { "bridge", "circle", "curve", "flatten", "relax", "space" }

return LT
