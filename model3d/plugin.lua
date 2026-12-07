-- Model 3D extension entry point: Sprite > 3D Model menu.
-- File > New with "3D Sprite" checked runs the Model3DOpen command.

function init(plugin)
  local dir = plugin.path
  MODEL3D_PREFS = plugin.preferences -- remembers docked / menu side / pixel size
  MODEL3D_CORE = dofile(app.fs.joinPath(dir, "core.lua"))
  MODEL3D_VIEW = dofile(app.fs.joinPath(dir, "view.lua"))
  MODEL3D_LOOPTOOLS = dofile(app.fs.joinPath(dir, "looptools.lua"))
  MODEL3D_EDITOR = dofile(app.fs.joinPath(dir, "editor.lua"))
  -- Scripting API for agents and scripts: Model3D.help()
  Model3D = dofile(app.fs.joinPath(dir, "api.lua"))

  local hasSprite = function() return app.sprite ~= nil end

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
