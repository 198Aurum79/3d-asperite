-- Model 3D extension entry point: View > 3D Model (toggle, F1 by default,
-- see keys.aseprite-keys) and the Sprite > 3D Model menu.
-- File > New with "3D Sprite" checked runs the Model3DOpen command.

function init(plugin)
  local dir = plugin.path
  MODEL3D_PREFS = plugin.preferences -- remembers docked / menu side / pixel size
  MODEL3D_CORE = dofile(app.fs.joinPath(dir, "core.lua"))
  MODEL3D_VIEW = dofile(app.fs.joinPath(dir, "view.lua"))
  MODEL3D_LOOPTOOLS = dofile(app.fs.joinPath(dir, "looptools.lua"))
  MODEL3D_TEXLAYERS = dofile(app.fs.joinPath(dir, "texlayers.lua"))
  MODEL3D_EDITOR = dofile(app.fs.joinPath(dir, "editor.lua"))
  -- Scripting API for agents and scripts: Model3D.help()
  Model3D = dofile(app.fs.joinPath(dir, "api.lua"))

  local hasSprite = function() return app.sprite ~= nil end

  -- View > 3D Model: shows/hides the 3D view (checked while it is open).
  -- Its default shortcut (F1) comes from keys.aseprite-keys (package.json).
  plugin:newCommand {
    id = "Model3DToggle", title = "3D Model", group = "view_animation_helpers",
    onclick = function()
      if MODEL3D_EDITOR.isOpen() then MODEL3D_EDITOR.close() else MODEL3D_EDITOR.open() end
    end,
    onenabled = function() return app.sprite ~= nil or MODEL3D_EDITOR.isOpen() end,
    onchecked = function() return MODEL3D_EDITOR.isOpen() end,
  }

  plugin:newMenuGroup { id = "model3d_menu", title = "3D Model", group = "sprite_properties" }
  plugin:newCommand {
    id = "Model3DOpen", title = "3D View", group = "model3d_menu",
    onclick = function() MODEL3D_EDITOR.open() end, onenabled = hasSprite,
  }
  plugin:newCommand {
    id = "Model3DExportOBJ", title = "Export OBJ...", group = "model3d_menu",
    onclick = function() MODEL3D_EDITOR.exportOBJ() end, onenabled = hasSprite,
  }
  plugin:newCommand {
    id = "Model3DTurntable", title = "Render Turntable...", group = "model3d_menu",
    onclick = function() MODEL3D_EDITOR.turntable() end, onenabled = hasSprite,
  }
end

function exit(plugin)
  if MODEL3D_EDITOR then MODEL3D_EDITOR.close() end
end
