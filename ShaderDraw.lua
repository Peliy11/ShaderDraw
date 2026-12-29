--!native
--!optimize 2
--[[
	ShaderDraw - animated procedural shaders for your own held items and 2D UI.

	local ShaderDraw = loadstring(readfile("ShaderDraw.lua"))()
	local shader = ShaderDraw.new("Thunder", { Color = Color3.fromRGB(239, 186, 227) })
	shader:AttachHeld()

	See README.md for every option.
]]

local AssetService = game:GetService("AssetService")
local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local N = 256 -- texture resolution, must be a power of two
local MAX = 4095 -- highest combined field value
local FILE_FRAMES = 32 -- frames baked when falling back to image files
local FILE_FPS = 12
local FOLDER = "ShaderDraw"

local floor, sin, cos, exp, abs = math.floor, math.sin, math.cos, math.exp, math.abs
local readu16, writeu16, writeu32, writeu8 = buffer.readu16, buffer.writeu16, buffer.writeu32, buffer.writeu8
local band, bxor, rshift, bnot = bit32.band, bit32.bxor, bit32.rshift, bit32.bnot

----------------------------------------------------------------------
-- Tileable noise
----------------------------------------------------------------------

local function newNoise(seed)
	local rng = Random.new(seed)
	local perm, gx, gy = {}, {}, {}
	for i = 0, 255 do
		perm[i] = i
		local a = rng:NextNumber() * math.pi * 2
		gx[i], gy[i] = cos(a), sin(a)
	end
	for i = 255, 1, -1 do
		local j = rng:NextInteger(0, i)
		perm[i], perm[j] = perm[j], perm[i]
	end

	-- Perlin noise that repeats every `period` cells
	local function noise(x, y, period)
		local x0, y0 = floor(x), floor(y)
		local fx, fy = x - x0, y - y0
		local xa, ya = x0 % period, y0 % period
		local xb, yb = (xa + 1) % period, (ya + 1) % period
		local pa, pb = perm[xa % 256], perm[xb % 256]
		local aa, ba = perm[(pa + ya) % 256], perm[(pb + ya) % 256]
		local ab, bb = perm[(pa + yb) % 256], perm[(pb + yb) % 256]
		local u = fx * fx * fx * (fx * (fx * 6 - 15) + 10)
		local v = fy * fy * fy * (fy * (fy * 6 - 15) + 10)
		local n00 = gx[aa] * fx + gy[aa] * fy
		local n10 = gx[ba] * (fx - 1) + gy[ba] * fy
		local n01 = gx[ab] * fx + gy[ab] * (fy - 1)
		local n11 = gx[bb] * (fx - 1) + gy[bb] * (fy - 1)
		local top = n00 + u * (n10 - n00)
		return (top + v * (n01 + u * (n11 - n01) - top)) * 1.4
	end

	return function(x, y, period, octaves)
		local sum, amp, total = 0, 1, 0
		for _ = 1, octaves do
			sum += noise(x * period, y * period, period) * amp
			total += amp
			amp *= 0.5
			period *= 2
		end
		return sum / total
	end
end

----------------------------------------------------------------------
-- Themes
--
-- Each theme bakes two tileable fields (A and B). They slide over each
-- other at runtime and `Line(v, w)` turns their sum (-1..1) into brightness,
-- so the pattern keeps evolving at the cost of one table lookup a pixel.
-- `w` is the LineWidth setting. Themes with `Contours` draw thin lines, whose
-- width is corrected so that BlobSize does not thicken or break them.
----------------------------------------------------------------------

local function contour(v, level, width)
	local d = (v - level) / width
	return exp(-d * d)
end

local Themes = {
	Thunder = {
		Frequency = 4, Octaves = 5, Warp = 0.11, Contours = true,
		Line = function(v, w)
			return contour(v, 0, 0.011 * w)
				+ contour(v, 0.055, 0.006 * w) * 0.75
				+ contour(v, -0.07, 0.006 * w) * 0.6
				+ contour(v, 0.27, 0.012 * w) * 0.8
				+ contour(v, -0.29, 0.012 * w) * 0.7
				+ contour(v, 0, 0.09) * 0.13
		end,
	},
	Plasma = {
		Frequency = 3, Octaves = 2, Warp = 0.08,
		Line = function(v, w)
			return (0.5 + 0.5 * cos(v * 16)) ^ (3 / w)
		end,
	},
	Smoke = {
		Frequency = 3, Octaves = 5, Warp = 0.14,
		Line = function(v, w)
			return math.clamp(v * 1.7 + 0.3, 0, 1) ^ (1.6 / w)
		end,
	},
	Rings = {
		Frequency = 3, Octaves = 2, Warp = 0.05, Contours = true,
		Line = function(v, w)
			local d = abs((v * 9) % 1 - 0.5) / (0.09 * w)
			return exp(-d * d)
		end,
	},
}

local fieldCache = {}

-- Noise cells across the texture: whole cells only, or it would not tile
local function cellsFor(name, blobSize)
	return math.clamp(math.round(Themes[name].Frequency / math.max(blobSize, 0.01)), 1, 12)
end

local function bakeFields(name, seed, blobSize)
	local freq = cellsFor(name, blobSize)
	local key = name .. ":" .. seed .. ":" .. freq
	if fieldCache[key] then
		return fieldCache[key]
	end
	local theme = Themes[name]
	local function bake(fieldSeed)
		local fbm = newNoise(fieldSeed)
		local out = buffer.create(N * N * 2)
		local warp = theme.Warp * theme.Frequency / freq
		local clock = os.clock()
		for y = 0, N - 1 do
			local v = y / N
			for x = 0, N - 1 do
				local u = x / N
				local wx = fbm(u + 0.37, v + 0.11, freq, 3) * warp
				local wy = fbm(u + 0.71, v + 0.53, freq, 3) * warp
				local value = fbm(u + wx, v + wy, freq, theme.Octaves)
				writeu16(out, (y * N + x) * 2, floor(math.clamp(value * 0.5 + 0.5, 0, 1) * 2047))
			end
			if os.clock() - clock > 0.006 then -- keep the game smooth while baking
				task.wait()
				clock = os.clock()
			end
		end
		return out
	end
	local fields = { bake(seed), bake(seed + 7919) }
	fieldCache[key] = fields
	return fields
end

-- Precomputes the colour for every possible field value
local function buildPalette(props)
	local line = Themes[props.Theme].Line
	local bg, fg = props.Background, props.Color
	local width = math.max(props.LineWidth, 0.05)
	if Themes[props.Theme].Contours then
		width *= cellsFor(props.Theme, props.BlobSize) / Themes[props.Theme].Frequency
	end
	local colors = {}
	for i = 0, MAX do
		local k = math.clamp(line(i / MAX * 2 - 1, width) * props.Intensity, 0, 1.4)
		local c = bg:Lerp(fg, math.min(k, 1))
		if k > 1 then -- hot core
			c = c:Lerp(Color3.new(1, 1, 1), k - 1)
		end
		local r, g, b = floor(c.R * 255 + 0.5), floor(c.G * 255 + 0.5), floor(c.B * 255 + 0.5)
		colors[i] = r + g * 256 + b * 65536 + 4278190080
	end
	return colors
end

local function render(out, fields, palette, ax, ay, bx, by, shift)
	local A, B = fields[1], fields[2]
	local i = 0
	for y = 0, N - 1 do
		local ra, rb = ((y + ay) % N) * N, ((y + by) % N) * N
		for x = 0, N - 1 do
			local v = readu16(A, (ra + (x + ax) % N) * 2) + readu16(B, (rb + (x + bx) % N) * 2) + shift
			writeu32(out, i, palette[if v < 0 then 0 elseif v > MAX then MAX else v])
			i += 4
		end
	end
end

----------------------------------------------------------------------
-- PNG writer, used only by the file fallback
----------------------------------------------------------------------

local crcTable = {}
for i = 0, 255 do
	local c = i
	for _ = 1, 8 do
		c = if band(c, 1) == 1 then bxor(rshift(c, 1), 0xEDB88320) else rshift(c, 1)
	end
	crcTable[i] = c
end

local function encodePNG(pixels)
	local stride = N * 3 + 1
	local rawSize = stride * N
	local blocks = math.ceil(rawSize / 65535)
	local idatSize = 2 + blocks * 5 + rawSize + 4
	local out = buffer.create(8 + 25 + 12 + idatSize + 12)
	local pos = 0
	local function u8(v)
		writeu8(out, pos, v)
		pos += 1
	end
	local function u32(v)
		writeu32(out, pos, bit32.byteswap(v))
		pos += 4
	end
	local function text(s)
		buffer.writestring(out, pos, s)
		pos += #s
	end
	local function crc(from)
		local c = 0xFFFFFFFF
		for i = from, pos - 1 do
			c = bxor(crcTable[band(bxor(c, buffer.readu8(out, i)), 255)], rshift(c, 8))
		end
		u32(bnot(c))
	end

	text("\137PNG\r\n\26\n")
	u32(13)
	local start = pos
	text("IHDR")
	u32(N)
	u32(N)
	u8(8) u8(2) u8(0) u8(0) u8(0)
	crc(start)

	local raw = buffer.create(rawSize)
	local s1, s2 = 1, 0
	for y = 0, N - 1 do
		local row = y * stride + 1
		for x = 0, N - 1 do
			buffer.copy(raw, row + x * 3, pixels, (y * N + x) * 4, 3)
		end
	end
	for i = 0, rawSize - 1 do
		s1 = (s1 + buffer.readu8(raw, i)) % 65521
		s2 = (s2 + s1) % 65521
	end

	u32(idatSize)
	start = pos
	text("IDAT")
	u8(0x78) u8(0x01)
	local offset = 0
	while offset < rawSize do
		local size = math.min(65535, rawSize - offset)
		u8(if offset + size == rawSize then 1 else 0)
		buffer.writeu16(out, pos, size)
		buffer.writeu16(out, pos + 2, 65535 - size)
		pos += 4
		buffer.copy(out, pos, raw, offset, size)
		pos += size
		offset += size
	end
	u32(s2 * 65536 + s1)
	crc(start)

	u32(0)
	start = pos
	text("IEND")
	crc(start)
	return buffer.tostring(out)
end

----------------------------------------------------------------------
-- Shader object
----------------------------------------------------------------------

local Defaults = {
	Theme = "Thunder",
	Color = Color3.fromRGB(239, 186, 227),
	Background = Color3.fromRGB(14, 10, 18),
	Intensity = 1.1, -- line strength
	Brightness = 1.6, -- above 1 looks lit from within
	Transparency = 0,
	Speed = 1,
	Scale = 1, -- zooms the whole pattern, lines included
	BlobSize = 1, -- bigger blobs with the same line thickness
	LineWidth = 1, -- line thickness
	Offset = Vector2.zero, -- slides the pattern, in studs
	FPS = 30,
	Seed = 1,
	Visible = true,
	Outline = true,
	OutlineColor = Color3.fromRGB(255, 214, 250),
	OutlineTransparency = 0,
	Glow = true, -- soft halo around the outline
	GlowColor = Color3.fromRGB(239, 120, 227),
	GlowSize = 12, -- halo width in pixels
	GlowStrength = 0.45, -- 0 to 1
	ScreenSpace = false, -- the item becomes a window into one flat picture; set before attaching
}

local REPAINT = { Color = true, Background = true, Intensity = true, LineWidth = true }
local REBAKE = { Theme = true, Seed = true, BlobSize = true }
local STUDS_PER_TILE = 3
local GLOW_LAYERS = 6
local HIDDEN = CFrame.new(0, 1e5, 0)

local Shader = {}
local ShaderDraw = { Themes = Themes, Defaults = Defaults, Version = "1.4.0" }
local active = {}

local function check(key, value)
	local default = Defaults[key]
	if default == nil then
		error(("ShaderDraw: unknown property %q"):format(tostring(key)), 3)
	elseif typeof(value) ~= typeof(default) then
		error(("ShaderDraw: %s must be a %s, got %s"):format(key, typeof(default), typeof(value)), 3)
	elseif key == "Theme" and not Themes[value] then
		error(("ShaderDraw: unknown theme %q"):format(value), 3)
	end
end

local meta = {
	__index = function(self, key)
		local method = Shader[key]
		if method ~= nil then
			return method
		end
		return rawget(self, "_props")[key]
	end,
	__newindex = function(self, key, value)
		check(key, value)
		if self._props[key] == value then
			return
		end
		self._props[key] = value
		if REBAKE[key] then
			self:_rebuild()
		elseif REPAINT[key] then
			self._paletteDirty = true
		else
			self:_style()
		end
	end,
}

local function guiParent()
	if typeof(gethui) == "function" then
		return gethui()
	end
	local player = Players.LocalPlayer
	return player and player:FindFirstChildOfClass("PlayerGui")
end

-- Picks how frames reach the screen: a live EditableImage, or image files.
local function pickBackend()
	-- Try every step the live mode needs: some games and executors allow
	-- creating an image but not drawing to it or showing it on a part.
	local ok, image, content = pcall(function()
		local image = AssetService:CreateEditableImage({ Size = Vector2.new(N, N) })
		image:WritePixelsBuffer(Vector2.zero, Vector2.new(N, N), buffer.create(N * N * 4))
		local content = Content.fromObject(image)
		local texture, label = Instance.new("Texture"), Instance.new("ImageLabel")
		texture.TextureContent = content
		label.ImageContent = content
		texture:Destroy()
		label:Destroy()
		return image, content
	end)
	if ok and image then
		return "live", image, content
	end
	local reason = tostring(image)
	if typeof(getcustomasset) == "function" and typeof(writefile) == "function" then
		return "files"
	end
	error("ShaderDraw: live images failed (" .. reason .. ") and getcustomasset/writefile are unavailable", 3)
end

function ShaderDraw.new(theme, props)
	if typeof(theme) == "table" then
		theme, props = nil, theme
	end
	local values = table.clone(Defaults)
	for key, value in props or {} do
		check(key, value)
		values[key] = value
	end
	if theme then
		check("Theme", theme)
		values.Theme = theme
	end

	local backend, image, content = pickBackend()
	local self = setmetatable({
		_props = values,
		_backend = backend,
		_image = image or false,
		_content = content or false,
		_error = false,
		_pixels = buffer.create(N * N * 4),
		_targets = {}, -- [root] = { textures, connections, outline }
		_labels = {},
		_connections = {},
		_fields = false,
		_custom = false, -- frames from SetFrames, shown instead of the theme
		_aspect = 1,
		_files = {},
		_frames = false,
		_palette = false,
		_paletteDirty = false,
		_version = 0,
		_bakeVersion = 0,
		_time = 0,
		_next = 0,
		_layoutIn = 0,
		_frame = 0,
		_dead = false,
	}, meta)
	active[self] = true
	self:_rebuild()
	table.insert(self._connections, RunService.Heartbeat:Connect(function(dt)
		self:_try("drawing", self._step, self, dt)
	end))
	table.insert(self._connections, RunService.PreRender:Connect(function()
		self:_try("screen space", self._project, self)
		self:_try("glow", self._glow, self)
	end))
	return self
end

function ShaderDraw.clear()
	for shader in table.clone(active) do
		shader:Remove()
	end
end

-- Runs one part of the shader; an error there is kept for Status() and
-- reported once instead of silently repeating every frame
function Shader:_try(what, callback, ...)
	local ok, message = pcall(callback, ...)
	if not ok and not self._error then
		self._error = what .. ": " .. tostring(message)
		warn("[ShaderDraw] " .. self._error)
	end
	return ok
end

-- What the shader is doing right now, for troubleshooting
function Shader:Status()
	local parts, skins = 0, 0
	for _, target in self._targets do
		for _ in target.textures do
			parts += 1 / 6 -- one texture per face
		end
		for _ in target.skins do
			parts += 1
			skins += 1
		end
	end
	return {
		Mode = self._backend,
		Ready = (self._custom ~= false or self._palette ~= false) and (self._backend == "live" or self._frames ~= false),
		Parts = math.round(parts),
		ScreenParts = skins, -- parts drawn in screen space
		Error = self._error or nil,
	}
end

function Shader:_rebuild()
	local version = self._version + 1
	rawset(self, "_version", version)
	task.spawn(function()
		if self._fields then
			task.wait(0.1) -- let a dragged slider settle
			if self._dead or self._version ~= version then
				return
			end
		end
		local fields
		if not self:_try("pattern", function()
			fields = bakeFields(self._props.Theme, self._props.Seed, self._props.BlobSize)
		end) then
			return
		end
		if self._dead or self._version ~= version then
			return
		end
		rawset(self, "_fields", fields)
		rawset(self, "_paletteDirty", true)
	end)
end

-- Bakes a looping flipbook to disk (only when EditableImage is blocked)
function Shader:_bakeFiles()
	local version = self._bakeVersion + 1
	self._bakeVersion = version
	task.spawn(self._try, self, "image files", function()
		task.wait(0.25) -- let a dragged colour picker settle
		if self._dead or self._bakeVersion ~= version then
			return
		end
		if typeof(makefolder) == "function" and not (typeof(isfolder) == "function" and isfolder(FOLDER)) then
			makefolder(FOLDER)
		end
		local p = self._props
		local id = ("%s_%d_%s_%s_%d_%d_%d"):format(p.Theme, p.Seed, p.Color:ToHex(), p.Background:ToHex(),
			floor(p.Intensity * 100), floor(p.BlobSize * 100), floor(p.LineWidth * 100))
		local frames, preload = {}, {}
		for i = 0, FILE_FRAMES - 1 do
			local path = ("%s/%s_%02d.png"):format(FOLDER, id, i)
			if not (typeof(isfile) == "function" and isfile(path)) then
				local a = i / FILE_FRAMES * math.pi * 2
				local ox, oy = floor(cos(a) * 12 + 0.5), floor(sin(a) * 12 + 0.5)
				render(self._pixels, self._fields, self._palette, ox, oy, -oy, ox, floor(sin(a) * 60))
				writefile(path, encodePNG(self._pixels))
				task.wait()
			end
			if self._dead or self._bakeVersion ~= version then
				return
			end
			frames[i] = getcustomasset(path)
			local decal = Instance.new("Decal")
			decal.Texture = frames[i]
			table.insert(preload, decal)
		end
		pcall(ContentProvider.PreloadAsync, ContentProvider, preload)
		if self._dead or self._bakeVersion ~= version then
			return
		end
		rawset(self, "_preload", preload) -- keeps every frame in memory
		rawset(self, "_frames", frames)
	end)
end

-- Plays your own pictures instead of the theme. frames is a list of
-- { pixels = buffer of 256x256 RGBA, seconds = number, png = optional string }.
-- One picture is spread over the whole character; aspect is its width / height.
-- Pass nil to go back to the theme.
function Shader:SetFrames(frames, aspect)
	assert(frames == nil or typeof(frames) == "table" and #frames > 0, "ShaderDraw: SetFrames expects a list of frames")
	for _, frame in frames or {} do
		assert(typeof(frame.pixels) == "buffer" and buffer.len(frame.pixels) == N * N * 4,
			"ShaderDraw: every frame needs 256x256 RGBA pixels")
	end
	rawset(self, "_custom", frames or false)
	rawset(self, "_aspect", aspect or 1)
	rawset(self, "_frames", false)
	self._bakeVersion += 1
	self._frame, self._next, self._layoutIn = 0, 0, 0
	self._paletteDirty = not frames
	if frames and self._backend == "files" then
		self:_writeFrames(frames, self._bakeVersion)
	end
	self:_style()
	return self
end

function Shader:_writeFrames(frames, version)
	task.spawn(self._try, self, "image files", function()
		if typeof(makefolder) == "function" and not (typeof(isfolder) == "function" and isfolder(FOLDER)) then
			makefolder(FOLDER)
		end
		local id = floor(os.clock() * 1000) % 1e8
		local assets, preload = {}, {}
		for i, frame in frames do
			local path = ("%s/custom_%d_%03d.png"):format(FOLDER, id, i)
			writefile(path, frame.png or encodePNG(frame.pixels))
			table.insert(self._files, path)
			assets[i] = getcustomasset(path)
			local decal = Instance.new("Decal")
			decal.Texture = assets[i]
			table.insert(preload, decal)
			task.wait()
			if self._dead or self._bakeVersion ~= version then
				return
			end
		end
		pcall(ContentProvider.PreloadAsync, ContentProvider, preload)
		if self._dead or self._bakeVersion ~= version then
			return
		end
		rawset(self, "_preload", preload)
		rawset(self, "_frames", assets)
	end)
end

function Shader:_stepCustom(dt)
	if self._backend == "files" and not self._frames then
		return
	end
	self._next -= math.min(dt, 0.25) * self._props.Speed
	if self._next > 0 or self._frame > 0 and #self._custom == 1 then
		return
	end
	while self._next <= 0 do
		self._frame = self._frame % #self._custom + 1
		self._next += math.max(self._custom[self._frame].seconds, 0.02)
	end
	if self._backend == "files" then
		self:_show(self._frames[self._frame])
	else
		self:_write(self._custom[self._frame].pixels)
	end
end

-- Where every part sits when the character stands still, relative to its root
local function restPose(root)
	local base = root:FindFirstChild("HumanoidRootPart") or root:FindFirstChildWhichIsA("BasePart", true) or root
	local links = {}
	local function link(a, b, offset)
		if a and b then
			links[a], links[b] = links[a] or {}, links[b] or {}
			links[a][b], links[b][a] = offset, offset:Inverse()
		end
	end
	for _, joint in root:GetDescendants() do
		if joint:IsA("JointInstance") then
			link(joint.Part0, joint.Part1, joint.C0 * joint.C1:Inverse())
		elseif joint:IsA("AnimationConstraint") or joint:IsA("RigidConstraint") then
			local a, b = joint.Attachment0, joint.Attachment1
			if a and b and a.Parent:IsA("BasePart") and b.Parent:IsA("BasePart") then
				link(a.Parent, b.Parent, a.CFrame * b.CFrame:Inverse())
			end
		end
	end
	local rest, queue = { [base] = CFrame.identity }, { base }
	while #queue > 0 do
		local part = table.remove(queue)
		for other, offset in links[part] or {} do
			if not rest[other] then
				rest[other] = rest[part] * offset
				table.insert(queue, other)
			end
		end
	end
	return rest, base
end

-- Lines up the textures so all parts together show one picture
function Shader:_layout()
	local p = self._props
	for root, target in self._targets do
		local rest, base = restPose(root)
		local low, high = Vector3.one * math.huge, Vector3.one * -math.huge
		local places = {}
		local parts = {}
		for texture in target.textures do
			if texture.Parent then
				parts[texture.Parent] = true
			end
		end
		for part, skin in target.skins do
			parts[part] = true
			if (part.Size - skin.partSize).Magnitude > 0.01 then -- rescaled
				self:_removeSkin(target, part)
				task.spawn(self._try, self, "mesh", self._addSkin, self, target, part)
			end
		end
		for part in parts do
			if not places[part] then
				local place = (rest[part] or base.CFrame:ToObjectSpace(part.CFrame)).Position
				places[part] = place
				if part.Parent == root or part == root then -- hats and tools do not stretch the picture
					low, high = low:Min(place - part.Size / 2), high:Max(place + part.Size / 2)
				end
			end
		end
		if low.X > high.X then
			for part, place in places do
				low, high = low:Min(place - part.Size / 2), high:Max(place + part.Size / 2)
			end
		end
		local middle, span = (low + high) / 2, high - low
		local tall = math.max(span.Y, span.X / self._aspect, 0.05) * math.max(p.Scale, 0.01)
		local wide = tall * self._aspect
		target.base, target.middle, target.tall = base, middle, tall
		for texture in target.textures do
			local part = texture.Parent
			if not part or not self._custom then
				continue
			end
			local place, face = places[part] - middle, texture.Face
			-- blocks start a texture at the corner of the face, meshes at its centre
			local half = if part:IsA("TriangleMeshPart") then Vector3.zero else part.Size / 2
			-- how far into the picture this face starts, from its left and top edge
			local left, top = wide / 2, tall / 2 - place.Y - half.Y
			if face == Enum.NormalId.Front then
				left += -place.X - half.X
			elseif face == Enum.NormalId.Back then
				left += place.X - half.X
			elseif face == Enum.NormalId.Right then
				left += -place.Z - half.Z
			elseif face == Enum.NormalId.Left then
				left += place.Z - half.Z
			else
				left += place.X - half.X
				top = tall / 2 + place.Z - half.Z
			end
			texture.StudsPerTileU, texture.StudsPerTileV = wide, tall
			texture.OffsetStudsU = left + p.Offset.X
			texture.OffsetStudsV = top + p.Offset.Y
		end
	end
end

function Shader:_step(dt)
	local p = self._props
	if self._custom or p.ScreenSpace then
		self._layoutIn -= dt
		if self._layoutIn <= 0 then
			self._layoutIn = 1 -- limbs and scaling can arrive late after a respawn
			self:_layout()
		end
	end
	if self._custom and p.Visible and (next(self._targets) or #self._labels > 0) then
		self:_stepCustom(dt)
		return
	elseif self._custom then
		return
	end
	if not self._fields or not p.Visible or (next(self._targets) == nil and #self._labels == 0) then
		return
	end
	self._time += dt * p.Speed
	self._next -= dt
	if self._paletteDirty then
		self._paletteDirty = false
		rawset(self, "_palette", buildPalette(p))
		self._next = 0
		if self._backend == "files" then
			self:_bakeFiles()
		end
	end

	local t = self._time
	if self._backend == "files" then
		if self._frames then
			local index = floor(t * FILE_FPS) % FILE_FRAMES
			if index ~= self._frame then
				self._frame = index
				self:_show(self._frames[index])
			end
		end
		return
	end

	if self._next <= 0 then
		self._next = 1 / math.max(p.FPS, 1)
		render(self._pixels, self._fields, self._palette,
			floor(t * 7), floor(t * 11), floor(-t * 9), floor(-t * 5), floor(sin(t * 0.9) * 70))
		self:_write(self._pixels)
	end
end

function Shader:_write(pixels)
	local size = Vector2.new(N, N)
	self._image:WritePixelsBuffer(Vector2.zero, size, pixels)
	for _, target in self._targets do
		if target.image then
			target.image:WritePixelsBuffer(Vector2.zero, size, pixels)
		end
	end
end

function Shader:_show(asset)
	for _, target in self._targets do
		for texture in target.textures do
			texture.Texture = asset
		end
		for _, skin in target.skins do
			skin.mesh.TextureID = asset
		end
	end
	for _, label in self._labels do
		label.Image = asset
	end
end

function Shader:_styleTexture(texture)
	local p = self._props
	local b = p.Brightness
	texture.Color3 = Color3.new(b, b, b)
	texture.Transparency = if p.Visible then p.Transparency else 1
	if self._custom then
		return -- _layout places these
	end
	texture.StudsPerTileU = STUDS_PER_TILE * math.max(p.Scale, 0.01)
	texture.StudsPerTileV = texture.StudsPerTileU
	texture.OffsetStudsU = p.Offset.X
	texture.OffsetStudsV = p.Offset.Y
end

function Shader:_style()
	local p = self._props
	for root, target in self._targets do
		for texture in target.textures do
			self:_styleTexture(texture)
		end
		target.outline.Enabled = p.Visible and p.Outline
		for _, skin in target.skins do
			skin.mesh.Transparency = p.Transparency
		end
		for shirt in target.shirts do
			self:_try("t-shirt", function()
				shirt.Parent = if p.Visible then nil else root
			end)
		end
		target.outline.OutlineColor = p.OutlineColor
		target.outline.OutlineTransparency = p.OutlineTransparency
		local alpha = 1 - (1 - math.clamp(p.GlowStrength, 0, 0.99)) ^ (1 / GLOW_LAYERS)
		for _, shell in target.shells do
			for _, clone in shell.clones do
				clone.Color = p.GlowColor
				clone.Transparency = 1 - alpha
			end
		end
	end
	for _, label in self._labels do
		label.Visible = p.Visible
		label.ImageTransparency = p.Transparency
		label.TileSize = UDim2.fromOffset(N * p.Scale, N * p.Scale)
	end
	if self._custom or p.ScreenSpace then
		self:_layout()
	end
end

----------------------------------------------------------------------
-- Screen space
--
-- Each part gets a copy whose texture coordinates are worked out again every
-- frame from where its points land on the screen. The picture then stays flat
-- to the camera and the body only decides where it is visible.
----------------------------------------------------------------------

local function firstPerson(camera)
	return (camera.CFrame.Position - camera.Focus.Position).Magnitude < 1
end

-- Box with a grid on every side; power rounds it (2 = ball, nil = sharp box)
local function fillShape(mesh, size, power)
	local steps = 6
	for axis = 1, 3 do
		for side = -1, 1, 2 do
			local vertices, uvs = {}, {}
			for i = 0, steps do
				for j = 0, steps do
					local a, b = i / steps * 2 - 1, j / steps * 2 - 1
					local point = if axis == 1 then Vector3.new(side, a, b)
						elseif axis == 2 then Vector3.new(b, side, a)
						else Vector3.new(a, b, side)
					if power then
						point /= (abs(point.X) ^ power + abs(point.Y) ^ power + abs(point.Z) ^ power) ^ (1 / power)
					end
					local index = i * (steps + 1) + j
					vertices[index] = mesh:AddVertex(point * size / 2)
					uvs[index] = mesh:AddUV(Vector2.zero)
				end
			end
			for i = 0, steps - 1 do
				for j = 0, steps - 1 do
					local a = i * (steps + 1) + j
					local b, c, d = a + steps + 1, a + steps + 2, a + 1
					if side < 0 then
						b, d = d, b
					end
					for _, corners in { { a, b, c }, { a, c, d } } do
						local face = mesh:AddTriangle(vertices[corners[1]], vertices[corners[2]], vertices[corners[3]])
						mesh:SetFaceUVs(face, { uvs[corners[1]], uvs[corners[2]], uvs[corners[3]] })
					end
				end
			end
		end
	end
end

-- A mesh that can still grow reserves a lot of memory, so only one exists at a
-- time and it is swapped for a small fixed-size copy.
local building = false
local function buildShape(size, power)
	while building do
		task.wait()
	end
	building = true
	local mesh, small
	local ok, problem = pcall(function()
		mesh = AssetService:CreateEditableMesh()
		fillShape(mesh, size, power)
		small = AssetService:CreateEditableMeshAsync(Content.fromObject(mesh))
	end)
	if mesh then
		mesh:Destroy()
	end
	building = false
	if not ok then
		error(problem, 0)
	end
	return small
end

-- Returns an editable copy of how a part looks, its size and its offset from
-- the part. Errors when the shape is unknown or the mesh may not be loaded.
local function copyShape(part)
	local special = part:FindFirstChildWhichIsA("DataModelMesh")
	if part:IsA("MeshPart") then
		local ok, mesh = pcall(AssetService.CreateEditableMeshAsync, AssetService, part.MeshContent)
		if ok and mesh then
			return mesh, part.Size, Vector3.zero
		elseif part.Name == "Head" then
			return buildShape(part.Size, 3), part.Size, Vector3.zero
		end
		error("mesh not available")
	elseif special and special:IsA("SpecialMesh") then
		if special.MeshType == Enum.MeshType.FileMesh then
			local mesh = AssetService:CreateEditableMeshAsync(Content.fromUri(special.MeshId))
			local ids = mesh:GetVertices()
			local points = mesh:BatchGetValues(ids)
			local low, high = points[1], points[1]
			for _, point in points do
				low, high = low:Min(point), high:Max(point)
			end
			local center = (low + high) / 2
			for i, point in points do
				points[i] = point - center
			end
			mesh:BatchSetValues(ids, points)
			return mesh, (high - low) * special.Scale, center * special.Scale + special.Offset
		elseif special.MeshType == Enum.MeshType.Head then
			local size = Vector3.one * math.min(part.Size.X, part.Size.Y, part.Size.Z) * special.Scale
			return buildShape(size, 3), size, special.Offset
		elseif special.MeshType == Enum.MeshType.Sphere or special.MeshType == Enum.MeshType.Brick then
			local size = part.Size * special.Scale
			return buildShape(size, if special.MeshType == Enum.MeshType.Sphere then 2 else nil), size, special.Offset
		end
	elseif part:IsA("Part") and (part.Shape == Enum.PartType.Block or part.Shape == Enum.PartType.Ball) then
		return buildShape(part.Size, if part.Shape == Enum.PartType.Ball then 2 else nil), part.Size, Vector3.zero
	end
	error("shape not supported")
end

-- Returns false when this part cannot be copied
function Shader:_addSkin(target, part)
	local partSize = part.Size
	local try = (target.tries[part] or 0) + 1
	target.tries[part] = try
	local ok, skin = pcall(function()
		local editable, size, offset = copyShape(part)
		local points, ids, owner = {}, {}, {}
		for _, face in editable:GetFaces() do
			local uvs = editable:GetFaceUVs(face)
			for corner, vertex in editable:GetFaceVertices(face) do
				local uv = uvs[corner]
				local point = editable:GetPosition(vertex)
				if owner[uv] == nil then
					owner[uv] = point
					table.insert(ids, uv)
					table.insert(points, point)
				elseif not owner[uv]:FuzzyEq(point, 0.001) then
					-- one coordinate shared by several points: give this corner its own
					uv = editable:AddUV(Vector2.zero)
					editable:SetVertexFaceUV(vertex, face, uv)
					owner[uv] = point
					table.insert(ids, uv)
					table.insert(points, point)
				end
			end
		end
		-- a flat picture should not catch the light, so every normal points the same way
		local normals = editable:GetNormals()
		editable:BatchSetValues(normals, table.create(#normals, Vector3.new(0, -1, 0)))
		local mesh = AssetService:CreateMeshPartAsync(Content.fromObject(editable))
		local ratio = size / mesh.Size
		for i, point in points do
			points[i] = point * ratio
		end
		mesh.Size = size
		mesh.Name = "ShaderDrawSkin"
		mesh.Anchored = true
		mesh.CanCollide, mesh.CanTouch, mesh.CanQuery, mesh.CastShadow = false, false, false, false
		mesh.Material = Enum.Material.Neon
		mesh.Color = Color3.new(1, 1, 1)
		if self._backend == "live" then
			-- Meshes stay black on an image whose earlier meshes were destroyed, as
			-- happens on a respawn, so every item gets an image of its own.
			if not target.image then
				local all = Vector2.new(N, N)
				target.image = AssetService:CreateEditableImage({ Size = all })
				target.image:WritePixelsBuffer(Vector2.zero, all, self._image:ReadPixelsBuffer(Vector2.zero, all))
			end
			mesh.TextureContent = Content.fromObject(target.image)
		elseif self._frames then
			mesh.TextureID = self._frames[self._frame] or ""
		end
		return {
			editable = editable, mesh = mesh, points = points, ids = ids, partSize = partSize,
			uvs = table.create(#ids, Vector2.zero), offset = CFrame.new(offset),
		}
	end)
	if not ok then
		return target.tries[part] ~= try -- a newer attempt decides
	end
	if target.tries[part] ~= try or self._dead or target.gone or target.skins[part] or not part.Parent then
		skin.mesh:Destroy()
		skin.editable:Destroy()
		return true
	end
	skin.mesh.Transparency = self._props.Transparency
	skin.mesh.CFrame = HIDDEN
	skin.mesh.Parent = target.skinModel
	target.skins[part] = skin
	self._layoutIn = 0
	return true
end

local function hidePart(part, amount)
	part.LocalTransparencyModifier = amount
	for _, child in part:GetChildren() do
		if child:IsA("Decal") then
			child.LocalTransparencyModifier = amount
		end
	end
end

function Shader:_removeSkin(target, part)
	local skin = target.skins[part]
	if skin then
		target.skins[part] = nil
		hidePart(part, 0)
		skin.mesh:Destroy()
		skin.editable:Destroy()
	end
end

function Shader:_project()
	local camera = workspace.CurrentCamera
	if not camera then
		return
	end
	local p = self._props
	local view = camera.CFrame:Inverse()
	local close = firstPerson(camera)
	for root, target in self._targets do
		if next(target.skins) == nil or not target.base then
			continue
		end
		if not p.Visible then
			if target.skinModel.Parent then
				target.skinModel.Parent = nil
				for part in target.skins do
					hidePart(part, 0)
				end
			end
			continue
		end
		target.skinModel.Parent = root -- inside the item, so one outline goes around everything
		local center = view * (target.base.CFrame * target.middle)
		local depth = math.max(-center.Z, 0.1)
		local cx, cy = center.X / depth, center.Y / depth
		local ky = 0.85 * depth / target.tall -- a little larger than the body, which looks taller up close
		local kx = ky / self._aspect
		cx -= p.Offset.X / depth
		cy += p.Offset.Y / depth
		for part, skin in target.skins do
			hidePart(part, 1)
			local tool = part:FindFirstAncestorWhichIsA("Tool")
			if part.Transparency >= 1 or close and not tool then
				skin.mesh.CFrame = HIDDEN
				continue
			end
			local frame = part.CFrame * skin.offset
			skin.mesh.CFrame = frame
			local x, y, z, a, b, c, d, e, f, g, h, i = (view * frame):GetComponents()
			local uvs = skin.uvs
			for index, point in skin.points do
				local px, py, pz = point.X, point.Y, point.Z
				local w = 1 / math.max(-(g * px + h * py + i * pz + z), 0.05)
				uvs[index] = Vector2.new(
					0.5 + ((a * px + b * py + c * pz + x) * w - cx) * kx,
					0.5 - ((d * px + e * py + f * pz + y) * w - cy) * ky
				)
			end
			skin.editable:BatchSetValues(skin.ids, uvs)
		end
	end
end

----------------------------------------------------------------------
-- Glow
--
-- Faint neon copies sit directly behind the item as seen from the camera,
-- scaled up so they keep the same shape on screen. The item hides all of
-- each copy except the rim, and the stacked rims read as a soft halo.
----------------------------------------------------------------------

function Shader:_addShell(target, part)
	local clones = {}
	local mesh
	for i = 1, GLOW_LAYERS do
		local ok, clone = pcall(function()
			return part:Clone()
		end)
		if not ok or not clone then
			return
		end
		for _, child in clone:GetChildren() do
			if child:IsA("DataModelMesh") then
				if child:IsA("SpecialMesh") then
					child.TextureId = ""
					if child.MeshType == Enum.MeshType.FileMesh then
						mesh = child.Scale
					end
				end
			else
				child:Destroy()
			end
		end
		if clone:IsA("MeshPart") then
			clone.TextureID = ""
		elseif clone:IsA("PartOperation") then
			clone.UsePartColor = true
		end
		clone.Name = "ShaderDrawGlow"
		clone.Material = Enum.Material.Neon
		clone.Anchored = true
		clone.CanCollide, clone.CanTouch, clone.CanQuery = false, false, false
		clone.CastShadow = false
		clone.CFrame = HIDDEN
		clone.Parent = target.glow
		clones[i] = clone
	end
	target.shells[part] = { clones = clones, meshScale = mesh, size = Vector3.zero, grow = 0 }
end

function Shader:_removeShell(target, part)
	local shell = target.shells[part]
	if shell then
		target.shells[part] = nil
		for _, clone in shell.clones do
			clone:Destroy()
		end
	end
end

function Shader:_glow()
	local p = self._props
	local camera = workspace.CurrentCamera
	local on = p.Visible and p.Glow and camera ~= nil
	for _, target in self._targets do
		target.glow.Parent = if on then camera else nil
		if on and next(target.shells) then
			local eye = camera.CFrame.Position
			local look = camera.CFrame.LookVector
			-- depth range of the whole item: push just far enough to clear it,
			-- so the glow does not sink into the floor or a nearby wall
			local near, far = math.huge, 0.5
			for part in target.shells do
				local frame, half = part.CFrame, part.Size / 2
				local depth = (part.Position - eye):Dot(look)
				local reach = abs(frame.XVector:Dot(look)) * half.X
					+ abs(frame.YVector:Dot(look)) * half.Y
					+ abs(frame.ZVector:Dot(look)) * half.Z
				near, far = math.min(near, depth - reach), math.max(far, depth + reach)
			end
			near = math.max(near, 0.5)
			local k = math.max(far / near, 1) * 1.01
			local studsPerPixel = (near + far) * k * math.tan(math.rad(camera.FieldOfView / 2)) / camera.ViewportSize.Y

			local parts, frames = {}, {}
			for part, shell in target.shells do
				local hidden = part.Transparency >= 1
				if target.skins[part] then -- these are hidden by us
					hidden = hidden or firstPerson(camera) and not part:FindFirstAncestorWhichIsA("Tool")
				else
					hidden = hidden or part.LocalTransparencyModifier >= 0.9
				end
				local frame = if hidden then HIDDEN else part.CFrame.Rotation + eye + (part.Position - eye) * k
				local size, grow = part.Size * k, 2 * p.GlowSize * studsPerPixel
				local resize = (size - shell.size).Magnitude > size.Magnitude * 0.003 or abs(grow - shell.grow) > grow * 0.02
				if resize then
					shell.size, shell.grow = size, grow
				end
				for i, clone in shell.clones do
					if resize then
						local new = size + Vector3.one * grow * (i / GLOW_LAYERS) ^ 1.4
						clone.Size = new
						if shell.meshScale then -- file meshes ignore part size
							clone:FindFirstChildOfClass("SpecialMesh").Scale = shell.meshScale * (new / part.Size)
						end
					end
					table.insert(parts, clone)
					table.insert(frames, frame)
				end
			end
			workspace:BulkMoveTo(parts, frames, Enum.BulkMoveMode.FireCFrameChanged)
		end
	end
end

-- Only things that are yours: your character, your tools, your viewmodel.
local function isOwn(instance)
	if RunService:IsStudio() then
		return true
	end
	local player = Players.LocalPlayer
	local camera = workspace.CurrentCamera
	for _, root in { player.Character or false, player:FindFirstChildOfClass("Backpack") or false, camera or false } do
		if root and (instance == root or instance:IsDescendantOf(root)) then
			return true
		end
	end
	return false
end

function Shader:Attach(root)
	assert(typeof(root) == "Instance", "ShaderDraw: Attach expects an Instance")
	if not isOwn(root) then
		error("ShaderDraw: Attach only works on your own character, tools or viewmodel", 2)
	end
	if self._dead or self._targets[root] then
		return self
	end

	local target = { textures = {}, connections = {}, shells = {}, shirts = {}, skins = {}, redo = {}, tries = {}, glow = Instance.new("Model") }
	target.glow.Name = "ShaderDrawGlow"
	target.skinModel = Instance.new("Model")
	target.skinModel.Name = "ShaderDrawSkin"
	self._targets[root] = target

	local addTextures
	local function cover(part)
		if part:IsA("ShirtGraphic") then -- R6 draws T-shirts on top of textures
			target.shirts[part] = true
			return
		end
		if not part:IsA("BasePart") or part.Transparency >= 1 or part.Name == "ShaderDrawGlow" or part.Name == "ShaderDrawSkin" or target.shells[part] then
			return
		end
		self:_try("glow", self._addShell, self, target, part)
		if self._props.ScreenSpace then
			task.spawn(function() -- loading a mesh takes a moment
				if not self:_addSkin(target, part) and not target.gone and part.Parent then
					addTextures(part)
					self:_style()
				end
			end)
		else
			addTextures(part)
		end
	end
	local function uncover(part)
		self:_removeShell(target, part)
		self:_removeSkin(target, part)
		for texture in table.clone(target.textures) do
			if texture.Parent == part then
				texture:Destroy()
			end
		end
	end
	function addTextures(part)
		for _, face in Enum.NormalId:GetEnumItems() do
			local texture = Instance.new("Texture")
			texture.Name = "ShaderDraw"
			texture.Face = face
			texture.ZIndex = 100
			if self._backend == "live" then
				texture.TextureContent = self._content
			elseif self._frames then
				texture.Texture = self._frames[self._frame]
			end
			self:_styleTexture(texture)
			texture.Parent = part
			target.textures[texture] = true
			texture.Destroying:Once(function()
				target.textures[texture] = nil
			end)
		end
	end

	local outline = Instance.new("Highlight")
	outline.Name = "ShaderDraw"
	outline.FillTransparency = 1
	outline.DepthMode = Enum.HighlightDepthMode.Occluded
	outline.Adornee = root
	outline.Parent = guiParent() or root
	target.outline = outline

	cover(root)
	for _, descendant in root:GetDescendants() do
		cover(descendant)
	end
	table.insert(target.connections, root.DescendantAdded:Connect(function(part)
		if part.Name == "ShaderDrawSkin" then
			return
		elseif part:IsA("BasePart") then
			cover(part)
			self:_style()
		elseif part:IsA("DataModelMesh") and target.shells[part.Parent] and not target.redo[part.Parent] then
			-- the shape of a hat can arrive after the hat itself: start that part over
			local owner = part.Parent
			target.redo[owner] = true
			task.delay(0.2, function()
				target.redo[owner] = nil
				if self._targets[root] == target and owner:IsDescendantOf(root) then
					uncover(owner)
					cover(owner)
					self:_style()
				end
			end)
		elseif part:IsA("ShirtGraphic") and not target.shirts[part] then
			task.defer(function()
				if self._targets[root] == target then
					cover(part)
					self:_style()
				end
			end)
		end
	end))
	table.insert(target.connections, root.DescendantRemoving:Connect(function(part)
		task.defer(function() -- a part that left the tool should not keep the shader
			if part:IsA("BasePart") and not part:IsDescendantOf(root) then
				uncover(part)
			end
		end)
	end))
	table.insert(target.connections, root.Destroying:Connect(function()
		self:Detach(root)
	end))
	self:_style()
	return self
end

function Shader:Detach(root)
	local target = self._targets[root]
	if not target then
		return self
	end
	self._targets[root] = nil
	for _, connection in target.connections do
		connection:Disconnect()
	end
	for texture in table.clone(target.textures) do
		texture:Destroy()
	end
	target.gone = true
	for part in table.clone(target.skins) do
		self:_removeSkin(target, part)
	end
	target.outline:Destroy()
	target.glow:Destroy()
	target.skinModel:Destroy()
	if target.image then
		target.image:Destroy()
	end
	for shirt in target.shirts do
		pcall(function()
			shirt.Parent = root
		end)
	end
	return self
end

-- Follows whatever tool you are holding, through respawns and swaps
function Shader:AttachHeld()
	if self._held then
		return self
	end
	rawset(self, "_held", true)
	local player = Players.LocalPlayer
	local function watch(character)
		local function added(child)
			if child:IsA("Tool") and not self._dead then
				self:Attach(child)
			end
		end
		for _, child in character:GetChildren() do
			added(child)
		end
		table.insert(self._connections, character.ChildAdded:Connect(added))
		table.insert(self._connections, character.ChildRemoved:Connect(function(child)
			self:Detach(child)
		end))
	end
	if player.Character then
		watch(player.Character)
	end
	table.insert(self._connections, player.CharacterAdded:Connect(watch))
	return self
end

-- Shades your whole character and anything it holds, through respawns
function Shader:AttachCharacter()
	if self._character then
		return self
	end
	rawset(self, "_character", true)
	local player = Players.LocalPlayer
	if player.Character then
		self:Attach(player.Character)
	end
	table.insert(self._connections, player.CharacterAdded:Connect(function(character)
		self:Attach(character)
	end))
	table.insert(self._connections, player.CharacterRemoving:Connect(function(character)
		self:Detach(character)
	end))
	return self
end

-- 2D version: a normal ImageLabel filled with the shader. Pass any
-- ImageLabel properties, plus optional Corner (pixels) and Parent.
function Shader:Square(properties)
	properties = table.clone(properties or {})
	local parent, corner = properties.Parent, properties.Corner
	properties.Parent, properties.Corner = nil, nil

	local label = Instance.new("ImageLabel")
	label.Name = "ShaderDraw"
	label.BorderSizePixel = 0
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromOffset(200, 100)
	label.ScaleType = Enum.ScaleType.Tile
	if self._backend == "live" then
		label.ImageContent = self._content
	elseif self._frames then
		label.Image = self._frames[self._frame]
	end
	for key, value in properties do
		label[key] = value
	end
	if corner then
		local round = Instance.new("UICorner")
		round.CornerRadius = UDim.new(0, corner)
		round.Parent = label
	end
	if not parent then
		if not self._gui then
			local gui = Instance.new("ScreenGui")
			gui.Name = "ShaderDraw"
			gui.ResetOnSpawn = false
			gui.IgnoreGuiInset = true
			gui.Parent = guiParent()
			rawset(self, "_gui", gui)
		end
		parent = self._gui
	end
	label.Parent = parent
	table.insert(self._labels, label)
	label.Destroying:Once(function()
		local index = table.find(self._labels, label)
		if index then
			table.remove(self._labels, index)
		end
	end)
	self:_style()
	return label
end

function Shader:Remove()
	if self._dead then
		return
	end
	self._dead = true
	active[self] = nil
	if typeof(delfile) == "function" then
		for _, path in self._files do
			pcall(delfile, path)
		end
	end
	for _, connection in self._connections do
		connection:Disconnect()
	end
	for root in table.clone(self._targets) do
		self:Detach(root)
	end
	for _, label in table.clone(self._labels) do
		label:Destroy()
	end
	if self._gui then
		self._gui:Destroy()
	end
	if self._image then
		self._image:Destroy()
	end
end
Shader.Destroy = Shader.Remove

return ShaderDraw
