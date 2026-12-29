-- GIF player for Madium: wraps an animated GIF around your character,
-- or shows it on your screen.
--   B = switch between body and screen    J = open a GIF from your PC
--   P = pause    H = hide    Delete = remove
--   On screen: drag it with the mouse, scroll over it to resize
local SOURCE = "https://raw.githubusercontent.com/Peliy11/ShaderDraw/ee26451aa214c41f94390f5453894453593594d9/plasma.gif" -- link or workspace file
local ON_BODY = true -- true: on your character, false: on your screen
local SHADER = true -- true: your body is a window into one clean picture, false: wrapped around each limb
local GLOW = Color3.new(1, 1, 1) -- outline and glow on your character, or false for none

-- Screen mode
local HEIGHT = 220 -- starting height in pixels
local ROUNDING = 12 -- corner radius
local OPACITY = 1 -- 0 invisible, 1 solid

-- The exact library version this script needs, so a cached old copy is never used
local LIBRARY = "https://raw.githubusercontent.com/Peliy11/ShaderDraw/ee26451aa214c41f94390f5453894453593594d9/ShaderDraw.lua"

---------------------------------------------------------------- GIF decoder

local MAX_SIDE = 320 -- bigger GIFs are shrunk to this
local MAX_FRAMES = 150 -- longer GIFs skip frames
local MAX_BYTES = 64 * 1024 * 1024 -- memory limit for all frames together

local lastYield = os.clock()
local function breathe() -- keeps the game from freezing during long work
	if os.clock() - lastYield > 0.008 then
		task.wait()
		lastYield = os.clock()
	end
end

local CRC = { table.create(256, 0), table.create(256, 0), table.create(256, 0), table.create(256, 0) }
for i = 0, 255 do
	local c = i
	for _ = 1, 8 do
		c = if c % 2 == 1 then bit32.bxor(bit32.rshift(c, 1), 0xEDB88320) else bit32.rshift(c, 1)
	end
	CRC[1][i + 1] = c
end
for t = 2, 4 do
	for i = 1, 256 do
		local c = CRC[t - 1][i]
		CRC[t][i] = bit32.bxor(bit32.rshift(c, 8), CRC[1][bit32.band(c, 255) + 1])
	end
end

local function crc32(data, from, to) -- covers bytes from..to-1
	local t1, t2, t3, t4 = CRC[1], CRC[2], CRC[3], CRC[4]
	local c, i = 0xFFFFFFFF, from
	while i + 4 <= to do
		c = bit32.bxor(c, buffer.readu32(data, i))
		c = bit32.bxor(
			t4[bit32.band(c, 255) + 1],
			t3[bit32.extract(c, 8, 8) + 1],
			t2[bit32.extract(c, 16, 8) + 1],
			t1[bit32.rshift(c, 24) + 1]
		)
		i += 4
	end
	while i < to do
		c = bit32.bxor(bit32.rshift(c, 8), t1[bit32.band(bit32.bxor(c, buffer.readu8(data, i)), 255) + 1])
		i += 1
	end
	return bit32.bnot(c)
end

-- Uncompressed RGBA PNG, the format the Image drawing object gets
local function encodePng(pixels, w, h)
	local stride = w * 4 + 1
	local raw = buffer.create(stride * h)
	for y = 0, h - 1 do
		buffer.copy(raw, y * stride + 1, pixels, y * w * 4, w * 4)
	end
	local size = stride * h
	local blocks = math.ceil(size / 65535)
	local idat = size + blocks * 5 + 6
	local out = buffer.create(8 + 25 + 12 + idat + 12)
	local function u32(at, value)
		buffer.writeu32(out, at, bit32.byteswap(value))
	end
	buffer.writestring(out, 0, "\137PNG\r\n\26\n")
	u32(8, 13)
	buffer.writestring(out, 12, "IHDR")
	u32(16, w)
	u32(20, h)
	buffer.writeu8(out, 24, 8)
	buffer.writeu8(out, 25, 6)
	u32(29, crc32(out, 12, 29))
	u32(33, idat)
	buffer.writestring(out, 37, "IDAT\120\1")
	local at, from = 43, 0
	while from < size do
		local count = math.min(65535, size - from)
		buffer.writeu8(out, at, if from + count == size then 1 else 0)
		buffer.writeu16(out, at + 1, count)
		buffer.writeu16(out, at + 3, 65535 - count)
		buffer.copy(out, at + 5, raw, from, count)
		at += 5 + count
		from += count
	end
	local a, b = 1, 0
	for y = 0, h - 1 do
		for i = y * stride, y * stride + stride - 1 do
			a += buffer.readu8(raw, i)
			b += a
		end
		a %= 65521
		b %= 65521
	end
	u32(at, b * 65536 + a)
	u32(at + 4, crc32(out, 37, at + 4))
	buffer.writestring(out, at + 12, "IEND")
	u32(at + 16, crc32(out, at + 12, at + 16))
	return buffer.tostring(out)
end

local function gifSize(bytes)
	assert(#bytes > 13 and bytes:sub(1, 4) == "GIF8", "that is not a GIF file")
	return string.unpack("<I2I2", bytes, 7)
end

-- Returns { {png, seconds}, ... }, following GIF transparency and disposal rules.
-- With side set, frames are side x side and also have their raw pixels.
local function decodeGif(bytes, progress, side, wantPng)
	local w, h = gifSize(bytes)
	assert(w > 0 and h > 0 and w * h <= 4096 * 4096, "this GIF is too large")
	local data, length = buffer.fromstring(bytes), #bytes
	local pos

	local function palette(count)
		local colors = table.create(256, 0xFF000000)
		for i = 1, count do
			colors[i] = 0xFF000000 + buffer.readu8(data, pos) + buffer.readu8(data, pos + 1) * 256
				+ buffer.readu8(data, pos + 2) * 65536
			pos += 3
		end
		return colors
	end
	local function skipBlocks()
		while pos < length do
			local size = buffer.readu8(data, pos)
			pos += size + 1
			if size == 0 then
				return
			end
		end
	end

	local flags = buffer.readu8(data, 10)
	pos = 13
	local globalColors = if flags >= 128 then palette(2 ^ (flags % 8 + 1)) else nil
	local start = pos

	local total = 0 -- count the frames first, to pick a size that fits in memory
	while pos < length do
		local kind = buffer.readu8(data, pos)
		if kind == 0x21 then
			pos += 2
		elseif kind == 0x2C and pos + 10 < length then
			local f = buffer.readu8(data, pos + 9)
			pos += 11 + (if f >= 128 then 3 * 2 ^ (f % 8 + 1) else 0)
			total += 1
		else
			break
		end
		skipBlocks()
	end
	assert(total > 0, "this GIF has no frames")

	local every = math.ceil(total / MAX_FRAMES)
	local kept = math.ceil(total / every)
	local scale = math.min(1, MAX_SIDE / math.max(w, h), math.sqrt(MAX_BYTES / (kept * w * h * 4)))
	local outW, outH = math.max(1, math.round(w * scale)), math.max(1, math.round(h * scale))

	if side then
		outW, outH = side, side
	end

	local canvas = buffer.create(w * h * 4)
	local frames = {}
	local prefix, suffix, stack = buffer.create(8192), buffer.create(4096), buffer.create(4097)
	local delay, transparent, disposal = 0.1, -1, 0
	local index = 0
	pos = start

	local function drawFrame()
		local left, top = buffer.readu16(data, pos + 1), buffer.readu16(data, pos + 3)
		local fw, fh = buffer.readu16(data, pos + 5), buffer.readu16(data, pos + 7)
		local f = buffer.readu8(data, pos + 9)
		pos += 10
		local colors = if f >= 128 then palette(2 ^ (f % 8 + 1)) else globalColors
		assert(colors, "this GIF has no colors")
		local interlaced = bit32.btest(f, 64)
		local minBits = buffer.readu8(data, pos)
		pos += 1
		assert(minBits >= 1 and minBits <= 8, "this GIF is damaged")

		local clear = 2 ^ minBits
		for i = 0, clear - 1 do
			buffer.writeu8(suffix, i, i)
		end
		local codeBits, nextCode, previous, first = minBits + 1, clear + 2, -1, 0
		local bits, bitCount = 0, 0
		local blockEnd = pos
		local x, y, pass = 0, 0, 0
		local steps, starts = { 8, 8, 4, 2 }, { 0, 4, 2, 1 }

		while y < fh or interlaced and pass < 3 do
			while bitCount < codeBits do
				if pos >= blockEnd then
					local size = if pos < length then buffer.readu8(data, pos) else 0
					if size == 0 then
						return
					end
					pos += 1
					blockEnd = math.min(pos + size, length)
					if pos >= blockEnd then
						return
					end
				end
				bits += buffer.readu8(data, pos) * 2 ^ bitCount
				bitCount += 8
				pos += 1
			end
			local code = bits % 2 ^ codeBits
			bits = bits // 2 ^ codeBits
			bitCount -= codeBits

			if code == clear then
				codeBits, nextCode, previous = minBits + 1, clear + 2, -1
				continue
			elseif code == clear + 1 then
				break
			end

			local depth, walk = 0, code
			if previous >= 0 and code >= nextCode then
				buffer.writeu8(stack, 0, first)
				depth, walk = 1, previous
			end
			while walk > clear and depth < 4096 do
				buffer.writeu8(stack, depth, buffer.readu8(suffix, walk))
				depth += 1
				walk = buffer.readu16(prefix, walk * 2)
			end
			first = buffer.readu8(suffix, walk)
			buffer.writeu8(stack, depth, first)
			if previous >= 0 and nextCode < 4096 then
				buffer.writeu16(prefix, nextCode * 2, previous)
				buffer.writeu8(suffix, nextCode, first)
				nextCode += 1
				if nextCode == 2 ^ codeBits and codeBits < 12 then
					codeBits += 1
				end
			end
			previous = code

			for i = depth, 0, -1 do
				local color = buffer.readu8(stack, i)
				local px, py = left + x, top + y
				if color ~= transparent and px < w and py < h and y < fh then
					buffer.writeu32(canvas, (py * w + px) * 4, colors[color + 1])
				end
				x += 1
				if x == fw then
					x = 0
					if interlaced then
						y += steps[pass + 1]
						while y >= fh and pass < 3 do
							pass += 1
							y = starts[pass + 1]
						end
					else
						y += 1
					end
				end
			end
			breathe()
		end
		pos = blockEnd
	end

	while pos < length do
		local kind = buffer.readu8(data, pos)
		if kind == 0x21 then
			if buffer.readu8(data, pos + 1) == 0xF9 then
				local f = buffer.readu8(data, pos + 3)
				local hundredths = buffer.readu16(data, pos + 4)
				disposal = bit32.extract(f, 2, 3)
				delay = if hundredths < 2 then 0.1 else hundredths / 100
				transparent = if f % 2 == 1 then buffer.readu8(data, pos + 6) else -1
			end
			pos += 2
			skipBlocks()
		elseif kind == 0x2C and pos + 10 < length then
			local left, top = buffer.readu16(data, pos + 1), buffer.readu16(data, pos + 3)
			local fw, fh = buffer.readu16(data, pos + 5), buffer.readu16(data, pos + 7)
			local before
			if disposal == 3 then
				before = buffer.create(w * h * 4)
				buffer.copy(before, 0, canvas)
			end
			drawFrame()
			skipBlocks()

			if index % every == 0 then
				local image = canvas
				if side or outW ~= w or outH ~= h then
					image = buffer.create(outW * outH * 4)
					for oy = 0, outH - 1 do
						local row = (oy * h // outH) * w
						for ox = 0, outW - 1 do
							buffer.writeu32(image, (oy * outW + ox) * 4, buffer.readu32(canvas, (row + ox * w // outW) * 4))
						end
					end
				end
				table.insert(frames, {
					pixels = if side then image else nil,
					png = if not side or wantPng then encodePng(image, outW, outH) else nil,
					seconds = delay,
				})
			else
				frames[#frames].seconds += delay
			end
			index += 1
			if progress then
				progress(index / total)
			end
			breathe()

			if disposal == 3 then
				canvas = before
			elseif disposal == 2 then
				local span = (math.min(left + fw, w) - left) * 4
				if span > 0 then
					for row = top, math.min(top + fh, h) - 1 do
						buffer.fill(canvas, (row * w + left) * 4, 0, span)
					end
				end
			end
			delay, transparent, disposal = 0.1, -1, 0
		else
			break
		end
	end
	return frames
end

---------------------------------------------------------------- Gif object
-- Works like a Drawing object: Visible, Position, Size, Transparency,
-- Rounding, ZIndex, plus Playing, Speed and :Remove().

local Gif = {}

local function waitLoaded(object, seconds)
	local deadline = os.clock() + seconds
	while os.clock() < deadline do
		if object.Loaded then
			return true
		end
		task.wait()
	end
	return false
end

-- Madium's own GIF object is not in the docs yet, so its name and properties are
-- a guess based on Image. If anything does not match, the decoder is used instead.
local function tryNative(bytes)
	for _, name in { "Gif", "GIF" } do
		local made, object = pcall(Drawing.new, name)
		if made and object then
			local ok, loaded = pcall(function()
				object.Visible = false
				object.Position = Vector2.zero
				object.Size = Vector2.one
				object.Data = bytes
				return waitLoaded(object, 3)
			end)
			if ok and loaded then
				return object
			end
			pcall(function()
				object:Remove()
			end)
		end
	end
	return nil
end

function Gif.new(bytes, props, progress)
	local w, h = gifSize(bytes)
	local state = {
		Visible = true, Position = Vector2.zero, Size = Vector2.new(w, h),
		Transparency = 1, Rounding = 0, ZIndex = 1, Playing = true, Speed = 1,
	}
	for key, value in props or {} do
		state[key] = value
	end

	local native = tryNative(bytes)
	local images, seconds = {}, {}
	if native then
		images[1], seconds[1] = native, math.huge
	else
		local ok, problem = pcall(function()
			for i, frame in decodeGif(bytes, progress) do
				local image = Drawing.new("Image")
				images[i], seconds[i] = image, frame.seconds
				image.Visible = false
				image.Data = frame.png
				breathe()
			end
			waitLoaded(images[#images], 5)
		end)
		if not ok then
			for _, image in images do
				image:Remove()
			end
			error(problem, 0)
		end
	end

	local current, elapsed, removed = 1, 0, false
	local function apply()
		local image = images[current]
		image.Position, image.Size = state.Position, state.Size
		image.Transparency, image.ZIndex = state.Transparency, state.ZIndex
		pcall(function()
			image.Rounding = state.Rounding
		end)
		image.Visible = state.Visible
	end
	apply()

	local connection
	if #images > 1 then
		connection = game:GetService("RunService").Heartbeat:Connect(function(dt)
			if not state.Playing then
				return
			end
			elapsed += math.min(dt, 0.25) * state.Speed
			local old = current
			while elapsed >= seconds[current] do
				elapsed -= seconds[current]
				current = current % #images + 1
			end
			if current ~= old then
				apply()
				images[old].Visible = false
			end
		end)
	end

	local methods = { Native = native ~= nil, FrameCount = if native then nil else #images, PixelSize = Vector2.new(w, h) }
	function methods.Remove()
		if removed then
			return
		end
		removed = true
		if connection then
			connection:Disconnect()
		end
		for _, image in images do
			image:Remove()
		end
	end
	methods.Destroy = methods.Remove

	return setmetatable({}, {
		__index = function(_, key)
			local value = methods[key]
			if value == nil then
				value = state[key]
			end
			return value
		end,
		__newindex = function(_, key, value)
			assert(state[key] ~= nil, "Gif has no property " .. tostring(key))
			state[key] = value
			if not removed then
				apply()
			end
		end,
	})
end

---------------------------------------------------------------- Body

local library
local function newBody(bytes, progress)
	if not library then
		local chunk, problem = loadstring(game:HttpGet(LIBRARY))
		library = assert(chunk, problem)()
	end
	local w, h = gifSize(bytes)
	local shader = library.new("Thunder", {
		Brightness = 1, ScreenSpace = SHADER, GlowStrength = 0.2, Outline = GLOW ~= false, Glow = GLOW ~= false,
		OutlineColor = GLOW or Color3.new(1, 1, 1), GlowColor = GLOW or Color3.new(1, 1, 1),
	})
	local ok, problem = pcall(function()
		local frames = decodeGif(bytes, progress, 256, shader:Status().Mode == "files")
		shader:SetFrames(frames, w / h)
		shader:AttachCharacter()
		local deadline = os.clock() + 3 -- the body meshes take a moment
		while SHADER and shader:Status().ScreenParts == 0 and os.clock() < deadline do
			task.wait(0.1)
		end
	end)
	if not ok then
		shader:Remove()
		error(problem, 0)
	end
	local methods = { OnBody = true, Shader = shader, Playing = true }
	function methods.Remove()
		shader:Remove()
	end
	return setmetatable({}, {
		__index = function(_, key)
			if key == "Visible" then
				return shader.Visible
			end
			return methods[key]
		end,
		__newindex = function(_, key, value)
			if key == "Visible" then
				shader.Visible = value
			elseif key == "Playing" then
				methods.Playing = value
				shader.Speed = if value then 1 else 0
			end
		end,
	})
end

---------------------------------------------------------------- Controls

local env = getgenv and getgenv() or _G
if env.GifOverlay then
	env.GifOverlay() -- remove the previous one
end

local UserInputService = game:GetService("UserInputService")
local ContextActionService = game:GetService("ContextActionService")
local gif, grab
local alive, busy = true, false
local onBody, lastBytes, place = ON_BODY, nil, nil
local connections = {}

local label = Drawing.new("Text")
label.Size, label.Outline, label.Color = 18, true, Color3.new(1, 1, 1)
label.Position, label.ZIndex = Vector2.new(24, 96), 10
local labelId = 0
local function say(text, seconds)
	if not alive then
		return
	end
	labelId += 1
	local id = labelId
	label.Text, label.Visible = text, true
	if seconds then
		task.delay(seconds, function()
			if alive and labelId == id then
				label.Visible = false
			end
		end)
	end
end

local function play(getBytes)
	if busy then
		return
	end
	busy = true
	say("Loading GIF...")
	local ok, problem = pcall(function()
		local bytes = getBytes()
		if not bytes then
			say("", 0)
			return
		end
		local w, h = gifSize(bytes)
		local size = Vector2.new(HEIGHT * w / h, HEIGHT)
		local function progress(done)
			say(("Loading GIF... %d%%"):format(done * 100))
		end
		if gif and not gif.OnBody then
			place = gif.Position
		end
		local new = if onBody
			then newBody(bytes, progress)
			else Gif.new(bytes, {
				Position = place or Vector2.new(24, 164),
				Size = size, Rounding = ROUNDING, Transparency = OPACITY,
			}, progress)
		if not alive then
			new.Remove()
			return
		end
		if gif then
			gif.Remove()
		end
		gif, lastBytes = new, bytes
		local mode = if new.OnBody then "On your character (" .. (if new.Shader:Status().ScreenParts > 0 then "shader"
				elseif SHADER then "wrapped, this game does not allow the shader look" else "wrapped") .. ")"
			elseif new.Native then "native GIF object" else new.FrameCount .. " frames, Image mode"
		print("[Gif] playing, " .. mode)
		say(mode .. (if new.OnBody then "" else "\nDrag to move, scroll to resize")
			.. "\nB body/screen   J open   P pause   H hide   Delete remove", 8)
	end)
	if not ok then
		warn("[Gif] " .. tostring(problem))
		say("GIF error: " .. tostring(problem), 15)
	end
	busy = false
end

local function hovering()
	if not gif or gif.OnBody or not gif.Visible then
		return false
	end
	local offset = UserInputService:GetMouseLocation() - gif.Position
	return offset.X >= 0 and offset.Y >= 0 and offset.X <= gif.Size.X and offset.Y <= gif.Size.Y
end

-- Clicks and scrolls on the GIF are kept from reaching the game
local PRIORITY = Enum.ContextActionPriority.High.Value + 100
ContextActionService:BindActionAtPriority("GifOverlayDrag", function(_, state)
	if state == Enum.UserInputState.Begin and hovering() then
		grab = UserInputService:GetMouseLocation() - gif.Position
		return Enum.ContextActionResult.Sink
	elseif state ~= Enum.UserInputState.Begin and grab then
		grab = nil
		return Enum.ContextActionResult.Sink
	end
	return Enum.ContextActionResult.Pass
end, false, PRIORITY, Enum.UserInputType.MouseButton1)
ContextActionService:BindActionAtPriority("GifOverlayResize", function(_, _, input)
	if not hovering() then
		return Enum.ContextActionResult.Pass
	end
	local mouse = UserInputService:GetMouseLocation()
	local height = math.clamp(gif.Size.Y * 1.1 ^ math.sign(input.Position.Z), 40, 1200)
	local ratio = height / gif.Size.Y
	gif.Position = mouse - (mouse - gif.Position) * ratio -- stays under the mouse
	gif.Size *= ratio
	return Enum.ContextActionResult.Sink
end, false, PRIORITY, Enum.UserInputType.MouseWheel)

table.insert(connections, UserInputService.InputChanged:Connect(function(input)
	if grab and gif and not gif.OnBody and input.UserInputType == Enum.UserInputType.MouseMovement then
		gif.Position = UserInputService:GetMouseLocation() - grab
	end
end))

local function remove()
	if not alive then
		return
	end
	alive = false
	env.GifOverlay = nil
	for _, connection in connections do
		connection:Disconnect()
	end
	ContextActionService:UnbindAction("GifOverlayDrag")
	ContextActionService:UnbindAction("GifOverlayResize")
	if gif then
		gif.Remove()
	end
	label:Remove()
end
env.GifOverlay = remove

table.insert(connections, UserInputService.InputBegan:Connect(function(input, typing)
	if typing then
		return
	end
	if input.KeyCode == Enum.KeyCode.Delete then
		remove()
	elseif input.KeyCode == Enum.KeyCode.J then
		play(function()
			local item = openfiledialog({ title = "Choose a GIF", extensionFilter = { "gif" } })
			return item and item:Read()
		end)
	elseif gif and not busy and input.KeyCode == Enum.KeyCode.B then
		onBody = not onBody
		play(function()
			return lastBytes
		end)
	elseif gif and input.KeyCode == Enum.KeyCode.H then
		gif.Visible = not gif.Visible
	elseif gif and input.KeyCode == Enum.KeyCode.P then
		if gif.Native then
			say("Pause is not available with the native GIF object", 4)
		else
			gif.Playing = not gif.Playing
		end
	end
end))

play(function()
	if SOURCE:match("^https?://") then
		return game:HttpGet(SOURCE)
	end
	return readfile(SOURCE)
end)
