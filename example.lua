-- Loads the library from GitHub, so this file is all you need.
local ShaderDraw = loadstring(game:HttpGet("https://raw.githubusercontent.com/Peliy11/ShaderDraw/main/ShaderDraw.lua"))()

local shader = ShaderDraw.new("Thunder", {
	Color = Color3.fromRGB(239, 186, 227), -- the pink from the video
	Speed = 1,
	Scale = 1,
})

-- Shades whatever tool you are holding, through swaps and respawns
shader:AttachHeld()

-- Optional: the same shader as a 2D panel
-- shader:Square({ Size = UDim2.fromOffset(300, 120), Position = UDim2.fromOffset(40, 120), Corner = 10 })

-- Change anything live:
-- shader.Theme = "Rings"
-- shader.Color = Color3.fromRGB(90, 170, 255)

-- Turn it off:
-- shader:Remove()
