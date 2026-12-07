# 3D Aseprite: Model 3D

A low-poly 3D modeller inside Aseprite. The sprite is the model's texture: paint the
canvas and the model updates, or paint straight onto the model in the 3D view. The mesh
is saved in the sprite (as a user property), so **Undo/Redo** and **File > Save** cover
it the same way they cover the pixels.

The 3D view docks beside the sprite editor. It uses Blender-style keys and tools, and
includes LoopTools, an equivalent of Blender's LoopTools add-on.

![Edit Mode in the 3D view](docs/edit-mode.png)

## Contents

| Path | What it is |
| --- | --- |
| `model3d/` | The Aseprite extension (pure Lua, works in any Aseprite 1.3 build) |
| `aseprite-patch/new-sprite-3d.patch` | Optional C++ patch for the Aseprite source: adds a **3D Sprite** option to *File > New* with X / Y / Z inputs |

## Install the extension

**Easiest:** download `model3d-<version>.aseprite-extension` from the
[latest release](https://github.com/198Aurum79/3d-asperite/releases/latest). Open it
from Aseprite (*Edit > Preferences > Extensions > Add Extension*), or double-click it.

**From the source:**

1. Zip the *contents* of `model3d/` (so `package.json` sits at the top of the zip) and
   rename the zip to `model3d.aseprite-extension`.
2. Open it from Aseprite (*Edit > Preferences > Extensions > Add Extension*), or
   double-click it.

Or copy the `model3d` folder into Aseprite's `data/extensions/` folder.

Then open the view from **Sprite > 3D Model > 3D View**. The same menu has
**Export OBJ...** and **Render Turntable...**.

A sprite with no model starts as a flat plane. The plane covers the selection, or the
whole canvas when nothing is selected. If you applied the patch below, a 3D sprite starts
as a box instead.

## Optional: "3D Sprite" in File > New (C++ patch)

From the root of an Aseprite source checkout (made against v1.3.x):

```sh
git apply path/to/aseprite-patch/new-sprite-3d.patch
```

Re-run CMake, because new data files are picked up by a glob, then build. File > New
then gets a **3D Sprite** check box that turns *Width / Height* into **X / Y / Z**. It
creates a box whose unfolded faces are the canvas (`2*(X+Z)` by `Y+Z` pixels) and opens
the 3D view.

## Using the 3D view

The layout follows Blender:

- **Header:** Object/Edit mode, vertex/edge/face select, wireframe/solid/textured
  shading, x-ray and perspective/orthographic.
- **Gizmo (top right):** click an axis to view from it. Drag around it to orbit.
- **Status bar:** key hints and selection counts.
- **Side menu:** tools in collapsible sections. It can sit on either side.

**Painting.** Choose the Pencil, Eraser, Paint Bucket or Eyedropper, then:

- Left-drag paints on the model.
- Alt+click picks a color.
- Ctrl+wheel changes the brush size.

**Modelling.** Choose any other tool, such as Move.

| Key | Action |
| --- | --- |
| Tab | Object / Edit Mode |
| 1 / 2 / 3 | Vertex / edge / face select (Edit Mode) |
| G / R / S | Grab / rotate / scale. Then X/Y/Z locks to an axis, Shift+X/Y/Z to a plane. Type a number for an exact value. Ctrl toggles snapping. |
| O | Proportional editing (wheel sets its reach while moving) |
| E | Extrude |
| I | Inset |
| Ctrl+R | Loop cut (wheel sets the number of cuts) |
| M | Merge at center |
| F | Fill: new face from the selected vertices |
| Ctrl+M, then X/Y/Z | Mirror |
| Shift+A | Add a shape (cube, plane, cylinder, cone, pyramid, sphere) |
| Shift+D / Ctrl+D | Duplicate and move / duplicate in place |
| X or Delete | Delete |
| N | Flip normals |
| P / Ctrl+J | Separate / join |
| U | Pixel-perfect unwrap (painted pixels move with their faces) |
| A | Select all |
| Ctrl+I | Invert the selection |
| Ctrl+= / Ctrl+- | Grow / shrink the selection |
| L or double-click | Select linked |
| H / Shift+H / Alt+H | Hide the selection / hide the rest / show everything |

**Subdivide** is in the side menu.

![Wireframe shading, edge select, scaling in a plane](docs/wireframe.png)

### LoopTools

LoopTools has its own section in the side menu in Edit Mode, like Blender's LoopTools
add-on. Each tool works on loops. A loop is either the selected edges or the outline of
the selected faces.

| Tool | What it does |
| --- | --- |
| Bridge | Joins two loops with faces. Selected faces between them are removed first, so bridging two facing faces makes a tunnel or a connecting bar. With three or more loops it lofts through them in order. The model is then unwrapped so the new faces get texture space. |
| Circle | Turns each loop into a circle |
| Curve | Smooths each loop into a curve with even spacing |
| Flatten | Moves the selected vertices onto their best-fit plane |
| Relax | Smooths each loop and keeps its size. *Relax steps* sets the passes: 1, 3, 5, 10 or 25. |
| Space | Evens out the spacing of the vertices along each loop |

Blender's Gstretch is left out, because it draws with the grease pencil, which Aseprite
doesn't have. Loft is covered by Bridge with three or more loops.

![LoopTools in the side menu](docs/looptools.png)

**View:**

- Right or middle drag orbits; add Shift to pan. The wheel zooms.
- Numpad 1 / 3 / 7 show the front / right / top views (Ctrl for the opposite side).
- 5 switches between perspective and orthographic.
- Home frames the model; `.` frames the selection.
- Z cycles shading, Shift+Z toggles wireframe and Alt+Z toggles x-ray.

## Scripting API

The extension defines a global `Model3D` for scripts and AI agents. Call
`print(Model3D.help())` for the full reference. A few examples:

```lua
Model3D.new{ x = 16, y = 16, z = 16 }          -- new 3D sprite (a textured box)
Model3D.inset{ faces = "top", thickness = 3 }
Model3D.extrude{ faces = "top", distance = 6 }
Model3D.mirror{ axis = "X" }
Model3D.loopTool{ tool = "circle", faces = "top" }   -- LoopTools
Model3D.fill{ faces = "front", color = "#c58a4a" }
emit_image(Model3D.render{ yaw = -35, pitch = 28 })
```

Every edit is one undo step, and an open 3D view updates live.

## Files in `model3d/`

| File | Role |
| --- | --- |
| `plugin.lua` | Registers the menu commands and the `Model3D` global |
| `core.lua` | Mesh data and operations, unwrap, OBJ and PNG writing (no UI) |
| `view.lua` | Camera, software rasterizer and picking |
| `editor.lua` | The 3D view: drawing, menus and input |
| `looptools.lua` | LoopTools: bridge, circle, curve, flatten, relax, space (no UI) |
| `api.lua` | The `Model3D` scripting API |

## Licence

MIT; see [LICENSE](LICENSE). Contributors are listed in [CONTRIBUTORS.md](CONTRIBUTORS.md).

The patch in `aseprite-patch/` includes a few lines of Aseprite's own source as context
for its changes. Those lines stay under
[Aseprite's EULA](https://github.com/aseprite/aseprite/blob/main/EULA.txt). The MIT
licence covers only this project's own additions.
