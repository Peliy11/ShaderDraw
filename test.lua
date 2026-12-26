-- ShaderDraw test: shades YOUR character and whatever you hold, with a settings menu.
-- Loads the library from GitHub, so this file is all you need.
-- Keys: RightShift = menu, T = next theme, G = glow on/off, End = remove

local env = getgenv and getgenv() or _G

local function notify(text)
	pcall(function()
		game:GetService("StarterGui"):SetCore("SendNotification", { Title = "ShaderDraw", Text = text, Duration = 8 })
	end)
end

-- Puts the error on screen and in ShaderDraw_error.txt, so it is easy to send
local function fail(message)
	message = tostring(message)
	warn("[ShaderDraw] " .. message)
	pcall(function()
		writefile("ShaderDraw_error.txt", message)
	end)
	pcall(function()
		local gui = Instance.new("ScreenGui")
		gui.Name = "ShaderDrawError"
		local label = Instance.new("TextLabel")
		label.Size, label.Position = UDim2.new(1, -40, 0, 150), UDim2.fromOffset(20, 60)
		label.BackgroundColor3, label.TextColor3 = Color3.fromRGB(70, 16, 28), Color3.new(1, 1, 1)
		label.Font, label.TextSize, label.TextWrapped = Enum.Font.Code, 14, true
		label.Text = "ShaderDraw error (also saved to ShaderDraw_error.txt)\n\n" .. message
		label.Parent = gui
		gui.Parent = gethui and gethui() or game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")
		task.delay(40, gui.Destroy, gui)
	end)
end

notify("Loading...")

local function main()
	if env.ShaderDrawTest then
		env.ShaderDrawTest() -- clean up the previous run
	end

	local source = game:HttpGet("https://raw.githubusercontent.com/Peliy11/ShaderDraw/main/ShaderDraw.lua")
	local chunk, problem = loadstring(source)
	if not chunk then
		error("could not compile the library: " .. tostring(problem))
	end
	local ShaderDraw = chunk()
	local Players = game:GetService("Players")
	local UserInputService = game:GetService("UserInputService")

	local shader = ShaderDraw.new("Thunder")
	shader:AttachCharacter()

	local connections = {}
	local themes = { "Thunder", "Plasma", "Smoke", "Rings" }
	local index = 1

	local function make(class, props, parent)
		local object = Instance.new(class)
		for key, value in props do
			object[key] = value
		end
		object.Parent = parent
		return object
	end

	local gui = make("ScreenGui", { Name = "ShaderDrawMenu", ResetOnSpawn = false },
		gethui and gethui() or Players.LocalPlayer:WaitForChild("PlayerGui"))
	local window = make("Frame", {
		Size = UDim2.fromOffset(260, 0), AutomaticSize = Enum.AutomaticSize.Y,
		Position = UDim2.fromOffset(24, 90), BackgroundColor3 = Color3.fromRGB(18, 14, 24), BorderSizePixel = 0,
	}, gui)
	make("UICorner", { CornerRadius = UDim.new(0, 10) }, window)
	make("UIListLayout", { Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder }, window)
	make("UIPadding", {
		PaddingTop = UDim.new(0, 12), PaddingBottom = UDim.new(0, 12),
		PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12),
	}, window)

	shader:Square({ Parent = window, Size = UDim2.new(1, 0, 0, 56), Corner = 6 }) -- live preview

	local themeButton = make("TextButton", {
		Size = UDim2.new(1, 0, 0, 28), BackgroundColor3 = Color3.fromRGB(44, 34, 56), BorderSizePixel = 0,
		Font = Enum.Font.GothamMedium, TextSize = 13, TextColor3 = Color3.new(1, 1, 1), Text = "Theme: Thunder", LayoutOrder = 1,
	}, window)
	make("UICorner", { CornerRadius = UDim.new(0, 6) }, themeButton)

	local function nextTheme()
		index = index % #themes + 1
		shader.Theme = themes[index]
		themeButton.Text = "Theme: " .. themes[index]
	end
	table.insert(connections, themeButton.Activated:Connect(nextTheme))

	local dragging
	local function slider(name, min, max, value, apply)
		local row = make("Frame", {
			Size = UDim2.new(1, 0, 0, 32), BackgroundTransparency = 1, LayoutOrder = #window:GetChildren(),
		}, window)
		local label = make("TextLabel", {
			Size = UDim2.new(1, 0, 0, 16), BackgroundTransparency = 1, Font = Enum.Font.Gotham, TextSize = 12,
			TextColor3 = Color3.fromRGB(225, 215, 232), TextXAlignment = Enum.TextXAlignment.Left,
		}, row)
		local bar = make("TextButton", {
			Text = "", AutoButtonColor = false, Position = UDim2.fromOffset(0, 20), Size = UDim2.new(1, 0, 0, 10),
			BackgroundColor3 = Color3.fromRGB(44, 34, 56), BorderSizePixel = 0,
		}, row)
		local fill = make("Frame", { BackgroundColor3 = Color3.fromRGB(239, 186, 227), BorderSizePixel = 0 }, bar)
		make("UICorner", { CornerRadius = UDim.new(1, 0) }, bar)
		make("UICorner", { CornerRadius = UDim.new(1, 0) }, fill)

		local function set(new)
			label.Text = ("%s: %.2f"):format(name, new)
			fill.Size = UDim2.fromScale((new - min) / (max - min), 1)
			apply(new)
		end
		local function drag(x)
			set(min + (max - min) * math.clamp((x - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1))
		end
		table.insert(connections, bar.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragging = drag
				drag(input.Position.X)
			end
		end))
		set(value)
	end

	local hue, saturation = 0.87, 0.22
	local function recolor()
		shader.Color = Color3.fromHSV(hue, saturation, 0.94)
		shader.OutlineColor = Color3.fromHSV(hue, saturation * 0.7, 1)
		shader.GlowColor = Color3.fromHSV(hue, math.min(saturation * 2.3, 1), 0.94)
	end

	slider("Color", 0, 1, hue, function(v) hue = v recolor() end)
	slider("Color strength", 0, 1, saturation, function(v) saturation = v recolor() end)
	slider("Blob size", 0.4, 4, 1, function(v) shader.BlobSize = v end)
	slider("Line width", 0.4, 2.5, 1, function(v) shader.LineWidth = v end)
	slider("Zoom", 0.3, 4, 1, function(v) shader.Scale = v end)
	slider("Speed", 0, 5, 1, function(v) shader.Speed = v end)
	slider("Brightness", 0.3, 4, 1.6, function(v) shader.Brightness = v end)
	slider("Glow size", 0, 40, 12, function(v) shader.GlowSize = v end)
	slider("Glow strength", 0, 0.95, 0.45, function(v) shader.GlowStrength = v end)

	table.insert(connections, UserInputService.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			dragging(input.Position.X)
		end
	end))
	table.insert(connections, UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = nil
		end
	end))
	table.insert(connections, UserInputService.InputBegan:Connect(function(input, typing)
		if typing then
			return
		end
		if input.KeyCode == Enum.KeyCode.RightShift then
			gui.Enabled = not gui.Enabled
		elseif input.KeyCode == Enum.KeyCode.T then
			nextTheme()
		elseif input.KeyCode == Enum.KeyCode.G then
			shader.Glow = not shader.Glow
		elseif input.KeyCode == Enum.KeyCode.End then
			env.ShaderDrawTest()
		end
	end))

	env.ShaderDrawTest = function()
		for _, connection in connections do
			connection:Disconnect()
		end
		shader:Remove()
		gui:Destroy()
		env.ShaderDrawTest = nil
	end

	print("[ShaderDraw] v" .. ShaderDraw.Version .. " running, mode:", shader._backend)

	-- Say on screen whether it worked
	local deadline = os.clock() + 20
	while not shader:Status().Ready and not shader:Status().Error and os.clock() < deadline do
		task.wait(0.25)
	end
	if env.ShaderDrawTest then
		local status = shader:Status()
		local summary = ("v%s, mode %s, %d parts"):format(ShaderDraw.Version, status.Mode, status.Parts)
		if status.Error or not status.Ready then
			error(summary .. ", " .. (status.Error or "pattern never finished"), 0)
		end
		notify("Working: " .. summary)
	end
end

xpcall(main, function(message)
	fail(tostring(message) .. "\n" .. debug.traceback())
end)
