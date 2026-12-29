-- Live plasma on your own character, drawn by the graphics card (Madium).
--   [ and ] = zoom out / in    H = hide    Delete = remove
local ZOOM = 1.6 -- higher shows more, smaller plasma
local SPEED = 0.6
local LINES = Color3.fromRGB(255, 150, 226) -- hot lines
local PLASMA = Color3.fromRGB(122, 16, 190) -- clouds between them
local DARK = Color3.fromRGB(8, 3, 18)
local GLOW = Color3.fromRGB(232, 60, 210)
local GLOW_SIZE = 38 -- reach in pixels when you are close
local GLOW_STRENGTH = 1 -- 0 turns the glow off

local MASK = [[
float4 effect(Surface s)
{
	return float4(1, 1, 1, 1);
}
]]

local LOOK = [[
float3 plasma(float2 p, float t)
{
	for (int k = 1; k < 4; k++)
	{
		float2 q = p;
		p.x += 0.62 / k * sin(k * 1.7 * q.y + t + k * 1.3) + 0.25 * cos(t * 0.7);
		p.y += 0.62 / k * cos(k * 1.5 * q.x - t * 0.9 + k * 2.1) + 0.25 * sin(t * 0.6);
	}
	float w = sin(1.6 * p.x + t) + sin(1.4 * p.y - t * 0.8) + sin(1.1 * (p.x + p.y) + t * 1.3);
	float hot = pow(1 - saturate(abs(sin(w * 1.35))), 3.2);
	float cloud = 0.5 + 0.5 * sin(w * 0.9 + 1);
	float3 color = lerp(Dark, Plasma, cloud * cloud);
	color = lerp(color, Lines, saturate(hot * 1.1));
	return color + pow(hot, 4) * 0.45;
}

float4 effect(float2 uv)
{
	float2 pixel = AreaPos + uv * AreaSize;
	float2 at = pixel / Screen;
	float body = Mask.SampleLevel(MaskSampler, at, 0).r;

	// How much of the body is near this pixel: a soft halo outside, a rim inside
	float halo = 0, total = 0, edge = body;
	for (int ring = 1; ring <= 6; ring++)
	{
		float reach = ring / 6.0;
		float weight = exp(-2.2 * reach * reach);
		for (int step = 0; step < 14; step++)
		{
			float angle = (step + 0.5 * (ring % 2)) * 0.4487990;
			float2 way = float2(cos(angle), sin(angle));
			halo += weight * Mask.SampleLevel(MaskSampler, at + way * reach * GlowSize / Screen, 0).r;
			total += weight;
			if (ring == 1)
				edge = max(edge, Mask.SampleLevel(MaskSampler, at + way * 1.6 / Screen, 0).r);
		}
	}
	halo /= total;

	float3 inside = plasma((pixel - Center) / Height * 5 * Zoom, Clock);
	inside += Glow * pow(saturate(1 - halo), 2) * 0.9 * Strength;

	float outline = saturate(edge - body);
	float outside = max(saturate(pow(halo * 2, 1.35)) * 0.9 * Strength, outline);
	float3 color = lerp(lerp(Glow, 1, outline * 0.75), saturate(inside), body);
	return float4(color, max(body, outside * (1 - body)));
}
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local AssetService = game:GetService("AssetService")
local UserInputService = game:GetService("UserInputService")
local player = Players.LocalPlayer

local env = getgenv()
if env.PlasmaBody then
	env.PlasmaBody() -- remove the previous one
end
if env.GifOverlay then
	env.GifOverlay() -- the GIF version would cover the same body
end

local alive, shown = true, true
local connections, watch = {}, {}
local parts = {} -- [part] = { mesh, offset, radius }
local hidden = {} -- parts made invisible because the plasma replaces them

local label = Drawing.new("Text")
label.Position, label.Size, label.Outline, label.Color, label.ZIndex = Vector2.new(24, 96), 18, true, Color3.new(1, 1, 1), 10
local messageId = 0
local function say(text, seconds)
	messageId += 1
	local id = messageId
	label.Text, label.Visible = text, true
	task.delay(seconds, function()
		if alive and messageId == id then
			label.Visible = false
		end
	end)
end

local function newShader(domain, source, uniforms, bindings)
	local shader = Drawing.new("Shader")
	shader.Domain, shader.Source = domain, source
	if uniforms then
		shader.UniformTypes = uniforms
	end
	if bindings then
		shader.BindingTypes = bindings
	end
	local ok, problem = shader:Compile()
	if not ok then
		shader:Remove()
		error("shader: " .. tostring(problem), 0)
	end
	return shader
end

local maskShader = newShader("Surface", MASK)
local look = newShader("Canvas", LOOK, {
	AreaPos = "float2", AreaSize = "float2", Screen = "float2", Center = "float2",
	Height = "float", Zoom = "float", Clock = "float", GlowSize = "float", Strength = "float",
	Lines = "float3", Plasma = "float3", Dark = "float3", Glow = "float3",
}, { Mask = { Element = "float4" } })
look.Uniforms = { Lines = LINES, Plasma = PLASMA, Dark = DARK, Glow = GLOW, Strength = GLOW_STRENGTH }

local target = Drawing.new("RenderTarget")
look.Bindings = { Mask = target }

------------------------------------------------------------------ Body

local BOX = { 1, 3, 2, 2, 3, 4, 5, 6, 7, 6, 8, 7, 1, 2, 5, 2, 6, 5, 3, 7, 4, 4, 7, 8, 1, 5, 3, 3, 5, 7, 2, 4, 6, 4, 8, 6 }

-- Returns the shape of a part as a Madium mesh, and its offset from the part
local function buildMesh(part)
	local special = part:FindFirstChildWhichIsA("SpecialMesh")
	local vertices, indices, offset = {}, {}, Vector3.zero
	local ok = pcall(function()
		local content = if part:IsA("MeshPart") then part.MeshContent else Content.fromUri(special.MeshId)
		local source = AssetService:CreateEditableMeshAsync(content)
		local numbers, low, high = {}, Vector3.one * math.huge, -Vector3.one * math.huge
		for i, id in source:GetVertices() do
			local position = source:GetPosition(id)
			numbers[id], vertices[i] = i, position
			low, high = low:Min(position), high:Max(position)
		end
		for _, face in source:GetFaces() do
			for _, id in source:GetFaceVertices(face) do
				table.insert(indices, numbers[id])
			end
		end
		source:Destroy()
		local center, scale = Vector3.zero, nil
		if part:IsA("MeshPart") then
			center, scale = (low + high) / 2, part.Size / (high - low):Max(Vector3.one * 1e-4)
		else
			scale, offset = special.Scale, special.Offset
		end
		for i, position in vertices do
			vertices[i] = { Position = (position - center) * scale }
		end
	end)
	if not ok or #indices == 0 then -- shape not available: a box
		local half = part.Size / 2
		if special then
			half, offset = half * special.Scale, special.Offset
			if special.MeshType == Enum.MeshType.Head then
				half = Vector3.one * part.Size.Y * 0.6
			end
		end
		vertices, indices = {}, table.clone(BOX)
		for x = -1, 1, 2 do
			for y = -1, 1, 2 do
				for z = -1, 1, 2 do
					table.insert(vertices, { Position = Vector3.new(x, y, z) * half })
				end
			end
		end
	end
	local mesh = Drawing.new("Mesh")
	mesh.Vertices, mesh.Indices = vertices, indices
	if not mesh:Compile() then
		local problem = mesh.Error
		mesh:Remove()
		error("mesh: " .. problem, 0)
	end
	return mesh, CFrame.new(offset)
end

local function dropPart(part)
	if parts[part] then
		parts[part].mesh:Remove()
		parts[part] = nil
	end
end

local function addPart(part)
	if not part:IsA("BasePart") or part.Transparency >= 1
		or part.Name:find("^ShaderDraw") or part:FindFirstChildWhichIsA("WrapLayer") then
		return
	end
	task.spawn(function()
		local ok, mesh, offset = pcall(buildMesh, part)
		if not ok then
			warn("[Plasma] " .. part.Name .. ": " .. tostring(mesh))
		elseif not alive or not player.Character or not part:IsDescendantOf(player.Character) then
			mesh:Remove()
		else
			dropPart(part)
			parts[part] = { mesh = mesh, offset = offset, radius = part.Size.Magnitude / 2, size = part.Size }
		end
	end)
end

local function setHidden(character, on)
	if not on then
		for instance in hidden do
			instance.LocalTransparencyModifier = 0
		end
		table.clear(hidden)
		return
	end
	for _, instance in character:GetDescendants() do
		if instance:IsA("BasePart") or instance:IsA("Decal") then
			instance.LocalTransparencyModifier = 1
			hidden[instance] = true
		end
	end
end

local function follow(character)
	setHidden(nil, false)
	for part in table.clone(parts) do
		dropPart(part)
	end
	for _, connection in watch do
		connection:Disconnect()
	end
	table.clear(watch)
	for _, part in character:GetDescendants() do
		addPart(part)
	end
	table.insert(watch, character.DescendantAdded:Connect(function(added)
		task.wait(0.2) -- a hat's shape can arrive after the hat
		addPart(added)
	end))
	table.insert(watch, character.DescendantRemoving:Connect(function(removed)
		hidden[removed] = nil
		dropPart(removed)
	end))
end

-- The plasma is painted over the game, so it is only shown while the camera
-- can really see you.
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
local function inView(camera, character)
	local eye = camera.CFrame.Position
	for _, name in { "HumanoidRootPart", "Head" } do
		local part = character:FindFirstChild(name)
		if part then
			local ignore = { character }
			for _ = 1, 6 do
				rayParams.FilterDescendantsInstances = ignore
				local hit = workspace:Raycast(eye, part.Position - eye, rayParams)
				if not hit then
					return true
				elseif hit.Instance:IsA("Terrain") or hit.Instance.Transparency < 0.5 then
					break
				end
				table.insert(ignore, hit.Instance)
			end
		end
	end
	return false
end

----------------------------------------------------------------- Drawing

local visible = false
local clock = 0
RunService:BindToRenderStep("PlasmaBody", Enum.RenderPriority.Last.Value + 1, function(dt)
	clock += dt * SPEED
	local camera, character = workspace.CurrentCamera, player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	visible = shown and root ~= nil and next(parts) ~= nil
		and (camera.CFrame.Position - camera.Focus.Position).Magnitude > 1 -- not in first person
		and camera.CFrame:PointToObjectSpace(root.Position).Z < -1
		and inView(camera, character)
	if visible then
		setHidden(character, true)
	elseif next(hidden) then
		setHidden(nil, false)
	end
end)

local failed = false
local function paint()
	local camera, character = workspace.CurrentCamera, player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not visible or not root then
		return
	end
	local screen = camera.ViewportSize
	if target.Size ~= screen or not target.Compiled then
		target.Size = screen
		if not target:Compile() then
			error("target: " .. target.Error, 0)
		end
	end

	-- Your body as a white shape on black, and the area it covers
	local focal = screen.Y / 2 / math.tan(math.rad(camera.FieldOfView / 2))
	local low, high = screen, Vector2.zero
	DrawingImmediate.BeginTarget(target, Color3.new(0, 0, 0))
	local ok, problem = pcall(function()
		for part, entry in parts do
			local frame = part.CFrame * entry.offset
			local place = camera:WorldToViewportPoint(frame.Position)
			if place.Z > 0.1 and part.Transparency < 1 then
				DrawingImmediate.Mesh(entry.mesh, frame, maskShader)
				local center, reach = Vector2.new(place.X, place.Y), Vector2.one * (entry.radius * 1.2 * focal / place.Z)
				low, high = low:Min(center - reach), high:Max(center + reach)
			end
		end
	end)
	DrawingImmediate.EndTarget()
	if not ok then
		error(problem, 0)
	end

	local middle = camera:WorldToViewportPoint(root.Position)
	local height = 5.5 * focal / math.max(middle.Z, 0.5)
	local glow = GLOW_SIZE * math.clamp(height / 450, 0.2, 1.6)
	low = (low - Vector2.one * (glow + 4)):Max(Vector2.zero)
	high = (high + Vector2.one * (glow + 4)):Min(screen)
	if high.X <= low.X or high.Y <= low.Y then
		return
	end
	DrawingImmediate.Shader(low, high - low, look, {
		AreaPos = low, AreaSize = high - low, Screen = screen, Center = Vector2.new(middle.X, middle.Y),
		Height = height, Zoom = ZOOM, Clock = clock, GlowSize = glow,
	})
end

------------------------------------------------------------------ Control

local function remove()
	if not alive then
		return
	end
	alive = false
	env.PlasmaBody = nil
	RunService:UnbindFromRenderStep("PlasmaBody")
	for _, connection in connections do
		connection:Disconnect()
	end
	for _, connection in watch do
		connection:Disconnect()
	end
	setHidden(nil, false)
	for part in table.clone(parts) do
		dropPart(part)
	end
	for _, object in { look, maskShader, target, label } do
		object:Remove()
	end
end
env.PlasmaBody = remove

table.insert(connections, DrawingImmediate.GetPaint(1):Connect(function()
	if failed or not alive then
		return
	end
	local ok, problem = pcall(paint)
	if not ok then
		failed, shown = true, false -- gives your normal body back
		warn("[Plasma] " .. tostring(problem))
		say("Plasma error: " .. tostring(problem), 20)
	end
end))
table.insert(connections, player.CharacterAdded:Connect(follow))
table.insert(connections, UserInputService.InputBegan:Connect(function(input, typing)
	if typing then
		return
	elseif input.KeyCode == Enum.KeyCode.Delete then
		remove()
	elseif input.KeyCode == Enum.KeyCode.H then
		shown = not shown
	elseif input.KeyCode == Enum.KeyCode.LeftBracket or input.KeyCode == Enum.KeyCode.RightBracket then
		ZOOM = math.clamp(ZOOM * (if input.KeyCode == Enum.KeyCode.LeftBracket then 1.15 else 1 / 1.15), 0.3, 8)
		say(("Zoom %.2f"):format(ZOOM), 2)
	end
end))

if player.Character then
	follow(player.Character)
end
say("Plasma on\n[ zoom out   ] zoom in   H hide   Delete remove", 8)
