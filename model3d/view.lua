----------------------------------------------------------------------
-- Model 3D: camera, textured software rasterizer and picking (no UI)
----------------------------------------------------------------------
local floor, ceil, sqrt, abs, min, max, huge = math.floor, math.ceil, math.sqrt, math.abs, math.min, math.max, math.huge
local sin, cos, tan = math.sin, math.cos, math.tan

local core = MODEL3D_CORE
local Vw = {}
local NEAR = 0.05

----------------------------------------------------------------------
-- Camera: orbit around a target. yaw 0 looks from +Z (front).
----------------------------------------------------------------------
function Vw.makeView(W, H, cam)
  local cp, sp = cos(cam.pitch), sin(cam.pitch)
  local cy, sy = cos(cam.yaw), sin(cam.yaw)
  local ox, oy, oz = cp * sy, sp, cp * cy
  local V = { W = W, H = H, ortho = cam.ortho }
  V.fx, V.fy, V.fz = -ox, -oy, -oz
  V.rx, V.ry, V.rz = cy, 0, -sy
  V.ux = V.ry * V.fz - V.rz * V.fy
  V.uy = V.rz * V.fx - V.rx * V.fz
  V.uz = V.rx * V.fy - V.ry * V.fx
  V.ex, V.ey, V.ez = cam.tx + ox * cam.dist, cam.ty + oy * cam.dist, cam.tz + oz * cam.dist
  V.cx, V.cy = W / 2, H / 2
  local focal = (H / 2) / tan(cam.fov / 2)
  V.k = cam.ortho and focal / cam.dist or focal
  V.dist = cam.dist
  return V
end

-- Same camera at another resolution (s = scale factor)
function Vw.scaled(V, s)
  local n = {}
  for k, v in pairs(V) do n[k] = v end
  n.cx, n.cy, n.k = V.cx * s, V.cy * s, V.k * s
  n.W, n.H = ceil(V.W * s), ceil(V.H * s)
  return n
end

local function toView(V, x, y, z)
  local dx, dy, dz = x - V.ex, y - V.ey, z - V.ez
  return dx * V.rx + dy * V.ry + dz * V.rz,
         dx * V.ux + dy * V.uy + dz * V.uz,
         dx * V.fx + dy * V.fy + dz * V.fz
end
Vw.toView = toView

-- Screen position and depth key (bigger = closer), nil when behind the camera
function Vw.project(V, x, y, z)
  local vx, vy, vz = toView(V, x, y, z)
  if V.ortho then return V.cx + vx * V.k, V.cy - vy * V.k, -vz end
  if vz < NEAR then return nil end
  return V.cx + vx * V.k / vz, V.cy - vy * V.k / vz, 1 / vz
end

-- Pixels per world unit at a point (for mouse -> world deltas)
function Vw.ppuAt(V, x, y, z)
  if V.ortho then return V.k end
  local _, _, vz = toView(V, x, y, z)
  return V.k / max(vz, NEAR)
end

function Vw.segment(V, ax, ay, az, bx, by, bz)
  local x1, y1, z1 = toView(V, ax, ay, az)
  local x2, y2, z2 = toView(V, bx, by, bz)
  local k = V.k
  if V.ortho then return V.cx + x1 * k, V.cy - y1 * k, V.cx + x2 * k, V.cy - y2 * k end
  if z1 < NEAR and z2 < NEAR then return nil end
  if z1 < NEAR then
    local t = (NEAR - z1) / (z2 - z1)
    x1, y1, z1 = x1 + (x2 - x1) * t, y1 + (y2 - y1) * t, NEAR
  elseif z2 < NEAR then
    local t = (NEAR - z2) / (z1 - z2)
    x2, y2, z2 = x2 + (x1 - x2) * t, y2 + (y1 - y2) * t, NEAR
  end
  return V.cx + x1 * k / z1, V.cy - y1 * k / z1, V.cx + x2 * k / z2, V.cy - y2 * k / z2
end

function Vw.ray(V, mx, my)
  local a, b = (mx - V.cx) / V.k, (V.cy - my) / V.k
  if V.ortho then
    local back = V.dist * 4 + 10000
    return V.ex + V.rx * a + V.ux * b - V.fx * back,
           V.ey + V.ry * a + V.uy * b - V.fy * back,
           V.ez + V.rz * a + V.uz * b - V.fz * back,
           V.fx, V.fy, V.fz
  end
  return V.ex, V.ey, V.ez, V.fx + V.rx * a + V.ux * b, V.fy + V.ry * a + V.uy * b, V.fz + V.rz * a + V.uz * b
end

-- True when the face's front side is towards the camera
function Vw.frontFacing(V, nx, ny, nz, px, py, pz)
  if V.ortho then return nx * V.fx + ny * V.fy + nz * V.fz < 0 end
  return nx * (V.ex - px) + ny * (V.ey - py) + nz * (V.ez - pz) > 0
end

----------------------------------------------------------------------
-- Render target
----------------------------------------------------------------------
function Vw.target(w, h, old)
  if old and old.w == w and old.h == h then return old end
  return { w = w, h = h, col = {}, z = {}, parts = {} }
end

function Vw.clear(T)
  local col, z = T.col, T.z
  for i = 1, T.w * T.h do col[i] = 0; z[i] = -huge end
end

local PK = setmetatable({}, { __index = function(t, c)
  local s = string.pack("<I4", c)
  t[c] = s
  return s
end })

function Vw.toImage(T, img)
  if not img or img.width ~= T.w or img.height ~= T.h then img = Image(T.w, T.h, ColorMode.RGB) end
  local col, parts, n = T.col, T.parts, T.w * T.h
  for i = 1, n do parts[i] = PK[col[i]] end
  img.bytes = table.concat(parts, "", 1, n)
  return img
end

-- Shade tables: one per light level, color -> shaded color
local shadeTables = {}
local function shadeTable(level)
  local t = shadeTables[level]
  if not t then
    local s = level / 32
    t = setmetatable({}, { __index = function(tt, c)
      local r = min(255, floor((c & 255) * s + 0.5))
      local g = min(255, floor(((c >> 8) & 255) * s + 0.5))
      local b = min(255, floor(((c >> 16) & 255) * s + 0.5))
      local v = r | (g << 8) | (b << 16) | (c & 0xff000000)
      tt[c] = v
      return v
    end })
    shadeTables[level] = t
  end
  return t
end

-- Light from the upper front left
local LX, LY, LZ = -0.35, 0.85, 0.4
do local l = sqrt(LX * LX + LY * LY + LZ * LZ); LX, LY, LZ = LX / l, LY / l, LZ / l end

----------------------------------------------------------------------
-- Triangle rasterizer: depth test, perspective-correct (or affine) UVs,
-- alpha cutout. Corner attributes: x, y, depth, q (1/z or 1), u*q, v*q.
----------------------------------------------------------------------
local function rasterTri(T, tex, tw, th, shade,
                         x0, y0, d0, q0, u0, v0,
                         x1, y1, d1, q1, u1, v1,
                         x2, y2, d2, q2, u2, v2, tint, base)
  local area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
  if area > -1e-9 and area < 1e-9 then return end
  local W, H = T.w, T.h
  local minx = max(0, floor(min(x0, x1, x2)))
  local maxx = min(W - 1, ceil(max(x0, x1, x2)))
  local miny = max(0, floor(min(y0, y1, y2)))
  local maxy = min(H - 1, ceil(max(y0, y1, y2)))
  if minx > maxx or miny > maxy then return end
  local inv = 1 / area
  -- w0 = E(v1, v2, p) / area, w1 = E(v2, v0, p) / area
  local A0, B0 = -(y2 - y1) * inv, (x2 - x1) * inv
  local C0 = ((y2 - y1) * x1 - (x2 - x1) * y1) * inv
  local A1, B1 = -(y0 - y2) * inv, (x0 - x2) * inv
  local C1 = ((y0 - y2) * x2 - (x0 - x2) * y2) * inv
  local col, Z = T.col, T.z
  local tw1, th1 = tw - 1, th - 1
  -- UV centroid: samples are pulled a hair towards it so pixels on a face's
  -- UV border don't read the texel just outside the island
  local cu = (u0 / q0 + u1 / q1 + u2 / q2) / 3
  local cv = (v0 / q0 + v1 / q1 + v2 / q2) / 3
  local EPS = -1e-7
  for py = miny, maxy do
    local yc = py + 0.5
    local b0, b1 = B0 * yc + C0, B1 * yc + C1
    local row = py * W + 1
    for px = minx, maxx do
      local xc = px + 0.5
      local w0 = A0 * xc + b0
      if w0 >= EPS then
        local w1 = A1 * xc + b1
        if w1 >= EPS then
          local w2 = 1 - w0 - w1
          if w2 >= EPS then
            local d = w0 * d0 + w1 * d1 + w2 * d2
            local idx = row + px
            if d > Z[idx] then
              local q = w0 * q0 + w1 * q1 + w2 * q2
              local fu = (w0 * u0 + w1 * u1 + w2 * u2) / q
              local fv = (w0 * v0 + w1 * v1 + w2 * v2) / q
              local tu = floor(fu + (cu - fu) * 0.004)
              local tv = floor(fv + (cv - fv) * 0.004)
              if tu < 0 then tu = 0 elseif tu > tw1 then tu = tw1 end
              if tv < 0 then tv = 0 elseif tv > th1 then tv = th1 end
              local c = tex[tv * tw + tu + 1] or 0
              if c < 0x1000000 then c = base
              elseif base then c = c | 0xff000000 end
              if c then
                if shade then c = shade[c] end
                if tint then c = tint[c] end
                col[idx] = c
                Z[idx] = d
              end
            end
          end
        end
      end
    end
  end
end

-- Scratch arrays for clipping
local CX, CY, CZ, CU, CV = {}, {}, {}, {}, {}
local OX, OY, OZ, OU, OV = {}, {}, {}, {}, {}

-- Color of unpainted (transparent) texels unless opts.cutout
local UNPAINTED = 0xff7a7070

-- opts: cull, shading, affine, cutout, tintFaces = { [face] = tintTable },
-- hiddenObjs = { [object] = true }, hiddenFaces = { [face] = true }
function Vw.drawModel(T, V, m, tex, tw, th, opts)
  if not tex or tw < 1 or th < 1 then return end
  local ortho, k, cx, cy = V.ortho, V.k, V.cx, V.cy
  local cull, shading, affine = opts.cull, opts.shading, opts.affine
  local tints = opts.tintFaces
  local hidO, hidF = opts.hiddenObjs or {}, opts.hiddenFaces or {}
  local base = (not opts.cutout) and UNPAINTED or nil
  for _, o in ipairs(m.objects) do
    local verts = o.verts
    for _, f in ipairs(hidO[o] and {} or o.faces) do
      local idx, uvs = f.v, f.uv
      if not hidF[f] then
      local n = #idx
      local nx, ny, nz = core.faceNormal(o, f)
      local p0 = verts[idx[1]]
      local front = Vw.frontFacing(V, nx, ny, nz, p0[1], p0[2], p0[3])
      if front or not cull then
        local shade
        if shading then
          local l = nx * LX + ny * LY + nz * LZ
          if l < 0 then l = 0 end
          local s = 0.58 + 0.42 * l
          if not front then s = s * 0.6 end
          shade = shadeTable(floor(s * 32 + 0.5))
        elseif not front then
          shade = shadeTable(19)
        end
        -- to view space
        for j = 1, n do
          local p = verts[idx[j]]
          CX[j], CY[j], CZ[j] = toView(V, p[1], p[2], p[3])
          CU[j], CV[j] = uvs[j][1], uvs[j][2]
        end
        local m2 = n
        local SX, SY, SZ, SU, SV = CX, CY, CZ, CU, CV
        if not ortho then
          local allIn = true
          for j = 1, n do if CZ[j] < NEAR then allIn = false; break end end
          if not allIn then
            m2 = 0
            for j = 1, n do
              local j2 = j % n + 1
              local az, bz = CZ[j], CZ[j2]
              local ain, bin = az >= NEAR, bz >= NEAR
              if ain then
                m2 = m2 + 1
                OX[m2], OY[m2], OZ[m2], OU[m2], OV[m2] = CX[j], CY[j], az, CU[j], CV[j]
              end
              if ain ~= bin then
                local t = (NEAR - az) / (bz - az)
                m2 = m2 + 1
                OX[m2] = CX[j] + (CX[j2] - CX[j]) * t
                OY[m2] = CY[j] + (CY[j2] - CY[j]) * t
                OZ[m2] = NEAR
                OU[m2] = CU[j] + (CU[j2] - CU[j]) * t
                OV[m2] = CV[j] + (CV[j2] - CV[j]) * t
              end
            end
            SX, SY, SZ, SU, SV = OX, OY, OZ, OU, OV
          end
        end
        if m2 >= 3 then
          -- project: x, y, depth, q, u*q, v*q
          local P = {}
          for j = 1, m2 do
            local vz = SZ[j]
            local x, y, d, q
            if ortho then
              x, y, d, q = cx + SX[j] * k, cy - SY[j] * k, -vz, 1
            else
              local iz = 1 / vz
              x, y, d = cx + SX[j] * k * iz, cy - SY[j] * k * iz, iz
              q = affine and 1 or iz
            end
            P[j] = { x, y, d, q, SU[j] * q, SV[j] * q }
          end
          local a = P[1]
          local tint = tints and tints[f]
          for j = 2, m2 - 1 do
            local b, c = P[j], P[j + 1]
            rasterTri(T, tex, tw, th, shade,
              a[1], a[2], a[3], a[4], a[5], a[6],
              b[1], b[2], b[3], b[4], b[5], b[6],
              c[1], c[2], c[3], c[4], c[5], c[6], tint, base)
          end
        end
      end
      end
    end
  end
end

-- Depth key at a full-resolution screen point (for overlay visibility)
function Vw.depthAt(T, ps, sx, sy)
  local bx, by = floor(sx / ps), floor(sy / ps)
  if bx < 0 or by < 0 or bx >= T.w or by >= T.h then return -huge end
  return T.z[by * T.w + bx + 1]
end

function Vw.visible(T, ps, V, x, y, z)
  local sx, sy, d = Vw.project(V, x, y, z)
  if not sx then return false end
  local zb = Vw.depthAt(T, ps, sx - (V.ox or 0), sy) -- V.ox: viewport offset in the canvas
  if zb == -huge then return true end
  if V.ortho then return d >= zb - 0.6 end
  return d >= zb * 0.97
end

----------------------------------------------------------------------
-- Picking
----------------------------------------------------------------------
-- Ray vs model. opts: cull (front faces only), only (object index),
-- hiddenObjs / hiddenFaces (skipped, see drawModel)
-- Returns { oi, fi, t, x, y, z, u, v } for the closest hit.
function Vw.pickFace(m, V, mx, my, opts)
  local ox, oy, oz, dx, dy, dz = Vw.ray(V, mx, my)
  local hidO, hidF = opts.hiddenObjs or {}, opts.hiddenFaces or {}
  local best
  for oi, o in ipairs(m.objects) do
    if (not opts.only or opts.only == oi) and not hidO[o] then
      local verts = o.verts
      for fi, f in ipairs(o.faces) do
        local nx, ny, nz = core.faceNormal(o, f)
        local facing = nx * dx + ny * dy + nz * dz
        if (not opts.cull or facing < 0) and not hidF[f] then
          local idx = f.v
          local a = verts[idx[1]]
          for j = 2, #idx - 1 do
            local b, c = verts[idx[j]], verts[idx[j + 1]]
            -- Moller-Trumbore
            local e1x, e1y, e1z = b[1] - a[1], b[2] - a[2], b[3] - a[3]
            local e2x, e2y, e2z = c[1] - a[1], c[2] - a[2], c[3] - a[3]
            local px, py, pz = dy * e2z - dz * e2y, dz * e2x - dx * e2z, dx * e2y - dy * e2x
            local det = e1x * px + e1y * py + e1z * pz
            if det > 1e-12 or det < -1e-12 then
              local inv = 1 / det
              local sx, sy, sz = ox - a[1], oy - a[2], oz - a[3]
              local u = (sx * px + sy * py + sz * pz) * inv
              if u >= -1e-6 and u <= 1 + 1e-6 then
                local qx, qy, qz = sy * e1z - sz * e1y, sz * e1x - sx * e1z, sx * e1y - sy * e1x
                local v = (dx * qx + dy * qy + dz * qz) * inv
                if v >= -1e-6 and u + v <= 1 + 1e-6 then
                  local t = (e2x * qx + e2y * qy + e2z * qz) * inv
                  if t > 1e-6 and (not best or t < best.t) then
                    local ua, ub, uc = f.uv[1], f.uv[j], f.uv[j + 1]
                    local w = 1 - u - v
                    best = { oi = oi, fi = fi, t = t, tri = j,
                             x = ox + dx * t, y = oy + dy * t, z = oz + dz * t,
                             u = w * ua[1] + u * ub[1] + v * uc[1],
                             v = w * ua[2] + u * ub[2] + v * uc[2] }
                  end
                end
              end
            end
          end
        end
      end
    end
  end
  return best
end

-- Maps a texture point (u, v) on face f (triangle tri of its fan) to 3D
function Vw.uvTo3D(o, f, tri, u, v)
  local a, b, c = f.uv[1], f.uv[tri], f.uv[tri + 1]
  local det = (b[1] - a[1]) * (c[2] - a[2]) - (c[1] - a[1]) * (b[2] - a[2])
  if abs(det) < 1e-12 then return nil end
  local l1 = ((u - a[1]) * (c[2] - a[2]) - (c[1] - a[1]) * (v - a[2])) / det
  local l2 = ((b[1] - a[1]) * (v - a[2]) - (u - a[1]) * (b[2] - a[2])) / det
  local l0 = 1 - l1 - l2
  local A, B, Cc = o.verts[f.v[1]], o.verts[f.v[tri]], o.verts[f.v[tri + 1]]
  return l0 * A[1] + l1 * B[1] + l2 * Cc[1], l0 * A[2] + l1 * B[2] + l2 * Cc[2], l0 * A[3] + l1 * B[3] + l2 * Cc[3]
end

local function distToSeg(px, py, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local l = dx * dx + dy * dy
  local t = 0
  if l > 0 then t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / l)) end
  local x, y = ax + dx * t, ay + dy * t
  return sqrt((px - x) ^ 2 + (py - y) ^ 2)
end

-- Nearest edge (fi, j) of object o to the mouse, on faces facing the camera
function Vw.pickEdge(o, V, mx, my, radius, xray)
  local best, bd
  for fi, f in ipairs(o.faces) do
    local nx, ny, nz = core.faceNormal(o, f)
    local p0 = o.verts[f.v[1]]
    if xray or Vw.frontFacing(V, nx, ny, nz, p0[1], p0[2], p0[3]) then
      local n = #f.v
      for j = 1, n do
        local a, b = o.verts[f.v[j]], o.verts[f.v[j % n + 1]]
        local x1, y1, x2, y2 = Vw.segment(V, a[1], a[2], a[3], b[1], b[2], b[3])
        if x1 then
          local d = distToSeg(mx, my, x1, y1, x2, y2)
          if d <= radius and (not bd or d < bd) then best, bd = { fi = fi, j = j }, d end
        end
      end
    end
  end
  return best
end

return Vw
