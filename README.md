# ShaderDraw

Animated procedural shaders for your own held items and 2D UI, in one Luau file.

```lua
local ShaderDraw = loadstring(game:HttpGet("https://raw.githubusercontent.com/Peliy11/ShaderDraw/main/ShaderDraw.lua"))()
local shader = ShaderDraw.new("Thunder", { Color = Color3.fromRGB(239, 186, 227) })
shader:AttachHeld()
```

To use a local copy instead, put `ShaderDraw.lua` in your executor's workspace folder
and load it with `loadstring(readfile("ShaderDraw.lua"))()`.

## Settings menu

`test.lua` shades your own character and opens a small menu with sliders for colour,
blob size, line width, speed, brightness and glow:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Peliy11/ShaderDraw/main/test.lua"))()
```

## Methods

| Call | What it does |
|---|---|
| `ShaderDraw.new(theme, props)` | Creates a shader. Both arguments are optional. |
| `shader:AttachHeld()` | Shades whichever tool you hold, through swaps and respawns. |
| `shader:AttachCharacter()` | Shades your whole character and what it holds, through respawns. |
| `shader:Attach(instance)` | Shades one of your own tools, character parts or a viewmodel under the camera. |
| `shader:Detach(instance)` | Removes it from that instance. |
| `shader:Square(props)` | Returns an `ImageLabel` filled with the shader. Takes ImageLabel properties plus `Corner` and `Parent`. |
| `shader:Remove()` | Removes everything this shader made. |
| `shader:Status()` | Returns `Mode`, `Ready`, `Parts` and `Error`, for troubleshooting. |
| `ShaderDraw.clear()` | Removes every shader. |

## Properties

Set them in `new`, or any time later (`shader.Speed = 2`).

| Property | Default | Notes |
|---|---|---|
| `Theme` | `"Thunder"` | `Thunder`, `Plasma`, `Smoke`, `Rings` |
| `Color`, `Background` | pink, near black | Line and base colours |
| `Intensity` | `1.1` | Line strength |
| `Brightness` | `1.6` | Above 1 looks lit from within |
| `Transparency` | `0` | |
| `Speed` | `1` | |
| `BlobSize` | `1` | Size of the blobs, without thickening the lines |
| `LineWidth` | `1` | Line thickness |
| `Scale` | `1` | Zooms the whole pattern, lines included |
| `Offset` | `0, 0` | Slides the pattern, in studs |
| `FPS` | `30` | Pattern updates per second; lower it to save CPU |
| `Seed` | `1` | Changes the pattern |
| `Outline`, `OutlineColor`, `OutlineTransparency` | on, pale pink, `0` | Hidden behind walls like the item itself |
| `Glow` | `true` | Soft halo around the outline |
| `GlowColor`, `GlowSize`, `GlowStrength` | pink, `12`, `0.45` | Size is in pixels, strength is 0 to 1 |
| `Visible` | `true` | |

## Adding a theme

Add it before calling `new`. `Line` gets a value from -1 to 1 and the `LineWidth` setting, and returns brightness.
`Contours = true` keeps thin lines the same width when `BlobSize` changes.

```lua
ShaderDraw.Themes.Veins = {
	Frequency = 5, Octaves = 3, Warp = 0.2, Contours = true,
	Line = function(v, w) return math.exp(-(v / (0.03 * w)) ^ 2) end,
}
```

## How frames are drawn

Roblox scripts cannot run GPU shaders, so the pattern is computed on the CPU.
Where the game allows `EditableImage` it updates live. Where it does not, 32 looping
frames are saved as PNGs in a `ShaderDraw` folder and shown with `getcustomasset`.
That mode takes a few seconds to appear and to change colour, and is less smooth.

## GIF overlay

`gif.lua` is a separate script that puts an animated GIF on your screen in Madium:

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/Peliy11/ShaderDraw/main/gif.lua"))()
```

Drag to move it and scroll over it to resize. J opens a GIF from your PC, P pauses,
H hides and Delete removes it. To start with a different GIF, change `SOURCE` at the
top of the file.
