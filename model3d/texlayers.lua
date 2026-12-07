----------------------------------------------------------------------
-- Model 3D: one texture layer per shape
--
-- Each object can own a layer of the sprite, named like the object
-- ("Cube", "Sphere 2", ...); its name is saved in the mesh (o.layer).
-- Painting and fills on the object go to that layer. The 3D view still
-- shows all visible layers, so layers no object owns (a Background, an
-- agent's layer) keep showing on the model.
-- Every function here changes the sprite: call them inside a transaction.
----------------------------------------------------------------------
local floor, ceil, min, max, huge = math.floor, math.ceil, math.min, math.max, math.huge

local TL = {}
local pc = app.pixelColor

-- Image layers in stack order (bottom first), groups flattened
function TL.imageLayers(spr)
  local out = {}
  local function walk(list)
    for _, l in ipairs(list) do
      if l.isGroup then walk(l.layers)
      elseif l.isImage and not l.isTilemap then out[#out + 1] = l end
    end
  end
  walk(spr.layers)
  return out
end

function TL.find(spr, name)
  if not name then return nil end
  for _, l in ipairs(TL.imageLayers(spr)) do
    if l.name == name then return l end
  end
  return nil
end

-- The layer an object paints on, or nil (none, or it was renamed/deleted)
function TL.of(spr, o)
  return o and o.layer and TL.find(spr, o.layer) or nil
end

-- Names of the layers objects own
function TL.owned(m)
  local t = {}
  for _, o in ipairs(m.objects) do if o.layer then t[o.layer] = true end end
  return t
end

-- Visible, counting the groups it is in
function TL.visible(l)
  local p = l
  while p do
    local ok, v = pcall(function() return p.isVisible end)
    if not ok or v == nil then break end
    if not v then return false end
    local ok2, parent = pcall(function() return p.parent end)
    if not ok2 then break end
    p = parent
  end
  return true
end

local function taken(spr, m, name, except)
  local function walk(list)
    for _, l in ipairs(list) do
      if l.name == name then return true end
      if l.isGroup and walk(l.layers) then return true end
    end
    return false
  end
  if walk(spr.layers) then return true end
  for _, o in ipairs(m.objects) do
    if o ~= except and (o.name == name or o.layer == name) then return true end
  end
  return false
end

-- "Cube", then "Cube 2", "Cube 3"... free among layers and objects
function TL.uniqueName(spr, m, base, except)
  base = tostring(base or "Object"):gsub("%.part$", ""):gsub(" %d+$", "")
  if base == "" then base = "Object" end
  if not taken(spr, m, base, except) then return base end
  local i = 2
  while taken(spr, m, base .. " " .. i, except) do i = i + 1 end
  return base .. " " .. i
end

-- Gives o a new empty layer named after it (renaming o to match)
function TL.give(spr, m, o, base)
  local name = TL.uniqueName(spr, m, base or o.name, o)
  local l = spr:newLayer()
  l.name = name
  o.name, o.layer = name, name
  return l
end

-- Texels (keys y * W + x) whose centers are inside the object's UV faces
function TL.mask(o, W, H)
  local set = {}
  for _, f in ipairs(o.faces) do
    local uv = f.uv
    local n = #uv
    local area = 0
    for j = 1, n do
      local a, b = uv[j], uv[j % n + 1]
      area = area + a[1] * b[2] - b[1] * a[2]
    end
    if math.abs(area) > 1e-9 then
      local x0, y0, x1, y1 = huge, huge, -huge, -huge
      for _, p in ipairs(uv) do x0, y0, x1, y1 = min(x0, p[1]), min(y0, p[2]), max(x1, p[1]), max(y1, p[2]) end
      for ty = max(0, floor(y0)), min(H - 1, ceil(y1)) do
        for tx = max(0, floor(x0)), min(W - 1, ceil(x1)) do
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
          if inside then set[ty * W + tx] = true end
        end
      end
    end
  end
  return set
end

----------------------------------------------------------------------
-- Pixels
----------------------------------------------------------------------
local function clearValue(spr)
  if spr.colorMode == ColorMode.INDEXED then return spr.transparentColor end
  return 0
end

local function isClear(spr, px)
  local mode = spr.colorMode
  if mode == ColorMode.RGB then return pc.rgbaA(px) == 0 end
  if mode == ColorMode.GRAY then return pc.grayaA(px) == 0 end
  return px == spr.transparentColor
end

-- Full-canvas copy of a layer's cel at a frame (empty when it has none)
local function fullImage(spr, layer, frame)
  local img = Image(spr.spec)
  local cel = layer:cel(frame)
  if cel then img:drawImage(cel.image, cel.position) end
  return img, cel
end

local function store(spr, layer, frame, img, cel)
  if cel then
    cel.image = img
    cel.position = Point(0, 0)
  else
    spr:newCel(layer, frame, img, Point(0, 0))
  end
end

-- Copies the masked pixels of src to dst in every frame; move = true also
-- clears them from src (never from a Background layer)
function TL.copyMasked(spr, src, dst, mask, move)
  local W = spr.width
  for _, fr in ipairs(spr.frames) do
    if src:cel(fr) then
      local simg = fullImage(spr, src, fr)
      local dimg, dcel = fullImage(spr, dst, fr)
      local any = false
      for key in pairs(mask) do
        local x, y = key % W, key // W
        local px = simg:getPixel(x, y)
        if not isClear(spr, px) then dimg:drawPixel(x, y, px); any = true end
      end
      if any then
        store(spr, dst, fr, dimg, dcel)
        if move and not src.isBackground then TL.clearMasked(spr, src, mask, fr) end
      end
    end
  end
end

-- Clears the masked pixels of a layer (one frame, or all)
function TL.clearMasked(spr, layer, mask, onlyFrame)
  if layer.isBackground then return end
  local W = spr.width
  local value = clearValue(spr)
  for _, fr in ipairs(spr.frames) do
    if (not onlyFrame or fr == onlyFrame) and layer:cel(fr) then
      local img, cel = fullImage(spr, layer, fr)
      for key in pairs(mask) do img:drawPixel(key % W, key // W, value) end
      store(spr, layer, fr, img, cel)
    end
  end
end

-- Deletes the named layers that no object of m uses any more
function TL.dropUnused(spr, m, names)
  local owned = TL.owned(m)
  for _, name in ipairs(names) do
    if name and not owned[name] then
      local l = TL.find(spr, name)
      if l and #spr.layers > 1 then pcall(function() spr:deleteLayer(l) end) end
    end
  end
end

----------------------------------------------------------------------
-- Model operations
----------------------------------------------------------------------
-- A fresh 3D sprite: its box becomes "Cube", painted on the sprite's only
-- layer (renamed), or on a new "Cube" layer
function TL.setupFresh(spr, m)
  local o = m.objects[1]
  if not o or o.layer then return end
  local layers = TL.imageLayers(spr)
  if #spr.layers == 1 and #layers == 1 and not layers[1].isBackground then
    local name = TL.uniqueName(spr, m, o.name, o)
    layers[1].name = name
    o.name, o.layer = name, name
  else
    TL.give(spr, m, o)
  end
end

-- Objects added to m (already in m.objects) get their own layers
function TL.giveNew(spr, m, objs)
  for _, o in ipairs(objs) do
    o.layer = nil
    TL.give(spr, m, o)
  end
end

-- Integer box around an object's UVs
local function uvBox(o)
  local x0, y0, x1, y1 = huge, huge, -huge, -huge
  for _, f in ipairs(o.faces) do
    for _, p in ipairs(f.uv) do
      x0, y0, x1, y1 = min(x0, p[1]), min(y0, p[2]), max(x1, p[1]), max(y1, p[2])
    end
  end
  if x0 > x1 then return nil end
  return floor(x0), floor(y0), ceil(x1), ceil(y1)
end

-- Top-left of a free w x h spot in the texture (no face of m there, with
-- gap pixels around it), or nil
local function findSpace(spr, m, w, h, gap)
  local W, H = spr.width, spr.height
  local bw, bh = w + 2 * gap, h + 2 * gap
  if bw > W or bh > H then return nil end
  local occ = {}
  for _, o in ipairs(m.objects) do
    local x0, y0, x1, y1 = uvBox(o)
    if x0 then
      -- the faces themselves, not their whole box, so spots between islands count
      for k in pairs(TL.mask(o, W, H)) do occ[k] = true end
    end
  end
  -- summed-area table of occupied texels
  local W1 = W + 1
  local S = {}
  for x = 0, W do S[x] = 0 end
  for y = 1, H do
    local row, run = y * W1, 0
    S[row] = 0
    for x = 1, W do
      if occ[(y - 1) * W + (x - 1)] then run = run + 1 end
      S[row + x] = S[row - W1 + x] + run
    end
  end
  local function used(x, y)
    return S[(y + bh) * W1 + x + bw] - S[y * W1 + x + bw] - S[(y + bh) * W1 + x] + S[y * W1 + x]
  end
  for y = 0, H - bh do
    for x = 0, W - bw do
      if used(x, y) == 0 then return x + gap, y + gap end
    end
  end
  return nil
end

-- Copies the masked pixels of src, shifted by (du, dv), into dst (all frames)
local function copyShifted(spr, src, dst, mask, du, dv)
  local W = spr.width
  for _, fr in ipairs(spr.frames) do
    if src:cel(fr) then
      local simg = fullImage(spr, src, fr)
      local dimg, dcel = fullImage(spr, dst, fr)
      local any = false
      for key in pairs(mask) do
        local x, y = key % W, key // W
        local px = simg:getPixel(x, y)
        if not isClear(spr, px) then dimg:drawPixel(x + du, y + dv, px); any = true end
      end
      if any then store(spr, dst, fr, dimg, dcel) end
    end
  end
end

-- After object duplicates were added: pairs = { { orig, copy } ... }.
-- Each copy gets its own layer, and its own texture space: an exact copy
-- of the original's texture area, put in a free spot (the canvas grows
-- when there is none), so the copy looks the same and is painted apart.
function TL.duplicate(spr, m, pairsList, gap)
  gap = max(1, floor(gap or 2))
  for _, p in ipairs(pairsList) do
    local orig, copy = p[1], p[2]
    local src = TL.of(spr, orig)
    copy.layer = nil
    local x0, y0, x1, y1 = uvBox(orig)
    if not src or not x0 then
      copy.name = TL.uniqueName(spr, m, orig.name, copy)
    else
      local dst = TL.give(spr, m, copy, orig.name)
      local mask = TL.mask(orig, spr.width, spr.height)
      local w, h = x1 - x0, y1 - y0
      local X, Y = findSpace(spr, m, w, h, gap)
      if not X then
        -- no room: grow the canvas downwards (and wider if needed)
        local H0 = spr.height
        spr.width = max(spr.width, w + 2 * gap)
        spr.height = H0 + h + 2 * gap
        X, Y = gap, H0 + gap
      end
      local du, dv = X - x0, Y - y0
      for _, f in ipairs(copy.faces) do
        for _, uv in ipairs(f.uv) do uv[1], uv[2] = uv[1] + du, uv[2] + dv end
      end
      copyShifted(spr, src, dst, mask, du, dv)
    end
  end
end

-- After core.separate made m.objects[ni] from faces of object o: the new
-- object gets a layer and its painted pixels move there
function TL.separate(spr, m, o, n)
  local src = TL.of(spr, o)
  n.layer = nil
  if not src then
    n.name = TL.uniqueName(spr, m, o.name, n)
    return
  end
  local dst = TL.give(spr, m, n, o.name)
  TL.copyMasked(spr, src, dst, TL.mask(n, spr.width, spr.height), true)
end

-- Before core.join: what each joined object owns { layer, mask }
function TL.beforeJoin(spr, m, target, list)
  local info = {}
  for _, oi in ipairs(list) do
    local o = m.objects[oi]
    if oi ~= target and o.layer then
      info[#info + 1] = { name = o.layer, mask = TL.mask(o, spr.width, spr.height) }
    end
  end
  return info
end

-- After core.join: their pixels move to the joined object's layer
function TL.afterJoin(spr, m, t, info)
  local dst = TL.of(spr, t)
  local names = {}
  for _, it in ipairs(info) do
    local src = TL.find(spr, it.name)
    if src and dst and src ~= dst then TL.copyMasked(spr, src, dst, it.mask, true) end
    names[#names + 1] = it.name
  end
  if dst then TL.dropUnused(spr, m, names) end
end

-- Every object without a layer of its own gets one, and its painted
-- pixels move there from the layers no object owns. Returns how many.
function TL.split(spr, m)
  local W, H = spr.width, spr.height
  local count = 0
  for _, o in ipairs(m.objects) do
    if not TL.of(spr, o) then
      local owned = TL.owned(m)
      local shared = {}
      for _, l in ipairs(TL.imageLayers(spr)) do
        if not owned[l.name] then shared[#shared + 1] = l end
      end
      local mask = TL.mask(o, W, H)
      o.layer = nil
      local dst = TL.give(spr, m, o)
      for _, fr in ipairs(spr.frames) do
        -- what the shared layers show there, flattened
        local comp = Image(spr.spec)
        local any = false
        for _, l in ipairs(shared) do
          local cel = l:cel(fr)
          if cel and TL.visible(l) then comp:drawImage(cel.image, cel.position); any = true end
        end
        if any then
          local dimg, dcel = fullImage(spr, dst, fr)
          local painted = false
          for key in pairs(mask) do
            local x, y = key % W, key // W
            local px = comp:getPixel(x, y)
            if not isClear(spr, px) then dimg:drawPixel(x, y, px); painted = true end
          end
          if painted then
            store(spr, dst, fr, dimg, dcel)
            for _, l in ipairs(shared) do
              if TL.visible(l) then TL.clearMasked(spr, l, mask, fr) end
            end
          end
        end
      end
      count = count + 1
    end
  end
  return count
end

return TL
