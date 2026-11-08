--!strict
--!optimize 2
--!native

local StyleTypes = require("../UIParser/StyleTypes") 

local coreSheet: StyleSheet = Instance.new("StyleSheet")
-- coreSheet.Parent = game.ReplicatedStorage:WaitForChild("Design")
coreSheet.Name = "RBXML"

-- Style tokens are attributes on the sheet. Rules reference one with a "$Name" string,
-- e.g. BackgroundColor3 = "$Accent", and update whenever the token changes
local function SetTokens(tokens: { [string]: any })
	for name, value in tokens do
		coreSheet:SetAttribute(name, value)
	end
end

type Rules = {
	[string]: StyleRule
}

-- Top-level rules by selector, filled in by SetRule
const rules: Rules = {}

-- Typing props gives completions and type checking in the rule tables below
local function SetRule(selector: string, props: StyleTypes.StyleProps, parent: StyleRule?): StyleRule
	local rule = Instance.new("StyleRule")

	if props.Transition then
		rule:SetDefaultPropertyTransition(props.Transition)
	end

	if selector:find(":Hover") then
		rule.Priority = 3
	else
		rule.Priority = 2
	end

	-- StyleProps only describes the keys, so walk it as a plain table
	for prop: string, value: any in props :: { [string]: any } do
		if prop == "Transition" then
			continue
		elseif typeof(value) == "table" then
			SetRule(prop, value, rule)
		else
			rule:SetProperty(prop, value)
		end
	end

	rule.Name = selector
	rule.Selector = selector
	rule.Parent = parent or coreSheet

	-- Nested selectors like "::UIPadding" repeat across parents, so only key top-level rules
	if not parent then
		rules[selector] = rule
	end

	return rule
end

-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

-- Names must be valid attribute names: letters, digits and underscores only
SetTokens({
	-- Accent = Color3.fromRGB(164, 58, 58),
	-- BodyFont = Font.fromEnum(Enum.Font.RobotoMono),
	Padding = UDim.new(0, 4),
	ButtonPadding = UDim.new(0, 8),
	CornerRadius = UDim.new(0, 0),
	ContainerColor = Color3.fromHex("#333333"),
	ContainerStrokeColor = Color3.fromRGB(164, 166, 177),
	ButtonStrokeColor = Color3.fromRGB(164, 166, 177),
	ButtonColor = Color3.fromHex("#333333"),
	TextColor = Color3.fromHex("#F5F5F5"),
	FontSize = 16
})

-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

SetRule("size-0-20", {
	Size = UDim2.new(0, 0, 0, 20)
})

-- Fills the widget and scrolls vertically when the content is taller than it. The frame
-- itself mustn't auto-size, or it grows with its content and never has anything to scroll.
SetRule(".main-container", {
	Size = UDim2.fromScale(1, 1),
	-- Children scale against the canvas, so its width follows the widget. Its height
	-- starts at 0 and AutomaticCanvasSize grows it to fit the content, instead of
	-- the default of twice the frame's height.
	CanvasSize = UDim2.fromScale(1, 0),
	AutomaticCanvasSize = Enum.AutomaticSize.Y,
	ScrollingDirection = Enum.ScrollingDirection.Y,
	ScrollBarThickness = 0
	-- BackgroundColor3 = Color3.new(0.643137, 0.227451, 0.227451),
})

SetRule(".disabled,.disabled>>TextButton,ImageButton", {
	BackgroundTransparency = 0.5,
	TextTransparency = 0.5,
	Interactable = false,
})

SetRule(".container", {
	["::UIPadding"] = {
		PaddingLeft = "$Padding",
		PaddingRight = "$Padding",
		PaddingTop = "$Padding",
		PaddingBottom = "$Padding",
	},
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},
	["::UIStroke"] = {
		Color = "$ContainerStrokeColor",
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	},

	BackgroundColor3 = "$ContainerColor",
	BackgroundTransparency = 0,
})

SetRule(".container-no-padding", {
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},
	["::UIStroke"] = {
		Color = "$ContainerStrokeColor",
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	},

	BackgroundColor3 = "$ContainerColor",
	BackgroundTransparency = 0,
})

SetRule(".container-no-stroke", {
	["::UIPadding"] = {
		PaddingLeft = "$Padding",
		PaddingRight = "$Padding",
		PaddingTop = "$Padding",
		PaddingBottom = "$Padding",
	},
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},
	-- ["::UIStroke"] = {
	-- 	Color = "$ContainerStrokeColor",
	-- 	ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	-- },

	BackgroundColor3 = "$ContainerColor",
	BackgroundTransparency = 0,
})

SetRule(".container-no-padding-stroke", {
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},
	-- ["::UIStroke"] = {
	-- 	Color = "$ContainerStrokeColor",
	-- 	ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	-- },

	BackgroundColor3 = "$ContainerColor",
	BackgroundTransparency = 0,
})

-- Instance.new("UIPadding").pa
SetRule(".textlabel,.textbox", {
	["::UIPadding"] = {
		PaddingLeft = "$Padding",
		PaddingRight = "$Padding",
		PaddingTop = "$Padding",
		PaddingBottom = "$Padding",
	},
	["::UICorner"] = {
		CornerRadius = "$CornerRadius",
	},
	["::UISizeConstraint"] = {
		MinSize = Vector2.new(0, 20)
	},

	AutomaticSize = Enum.AutomaticSize.Y,
	Size = UDim2.fromScale(1, 0),
	TextWrapped = true,
	BackgroundTransparency = 1,
	FontFace = Font.fromEnum(Enum.Font.RobotoMono),
	TextSize = "$FontSize",
	TextXAlignment = Enum.TextXAlignment.Left,
	TextColor3 = "$TextColor"
})

SetRule(".assembly-name", {
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},
	["::UIStroke"] = {
		Color = "$ContainerStrokeColor",
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	},

	BackgroundColor3 = "$ContainerColor",
	BackgroundTransparency = 0,
	Size = UDim2.new(0, 0, 0, 20),
	AutomaticSize = Enum.AutomaticSize.X,
	ZIndex = 100,
	TextTruncate = Enum.TextTruncate.AtEnd
}).Priority = 3

SetRule(".textbutton", {
	["::UIPadding"] = {
		PaddingLeft = "$Padding",
		PaddingRight = "$Padding",
		PaddingTop = "$Padding",
		PaddingBottom = "$Padding",
	},
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},
	["::UIStroke"] = {
		Color = "$ButtonStrokeColor",
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	},
	["::UISizeConstraint"] = {
		MinSize = Vector2.new(0, 20)
	},

	-- Only grow in height. Growing in width lets a long label push the button past its
	-- container's padding instead of truncating.
	AutomaticSize = Enum.AutomaticSize.Y,
	Size = UDim2.new(1, 0, 0, 20),
	BackgroundTransparency = 0,
	FontFace = Font.fromEnum(Enum.Font.RobotoMono),
	TextSize = "$FontSize",
	TextTruncate = Enum.TextTruncate.AtEnd,
	BackgroundColor3 = "$ButtonColor",
	TextColor3 = "$TextColor"
})

SetRule(".divider", {
	Size = UDim2.new(1, 0, 0, 1),
	BackgroundColor3 = "$ButtonStrokeColor"
})

SetRule(".layer", {
	BackgroundColor3 = Color3.fromRGB(),
	BackgroundTransparency = 0.75
})

SetRule(".opaque", {
	BackgroundTransparency = 0,
})

SetRule(".hidden", {
	Visible = false,
})

-- For buttons in a vertical list. Fill also shrinks an item along its list's direction,
-- and a list in an auto-sized frame never has spare height, so it squeezes the button flat.
SetRule(".no-flex", {
	["::UIFlexItem"] = {
		FlexMode = Enum.UIFlexMode.None
	},
})

SetRule(".flex", {
	["::UIFlexItem"] = {
		FlexMode = Enum.UIFlexMode.Fill,
	},
})

SetRule(".flex-box-shrink", {
	["::UIFlexItem"] = {
		FlexMode = Enum.UIFlexMode.Custom,
		ShrinkRatio = 0,
		GrowRatio = 0
	},

	Size = UDim2.new(0, 0, 0, 20),
	AutomaticSize = Enum.AutomaticSize.Y
})

SetRule(".flex-box-grow", {
	["::UIFlexItem"] = {
		FlexMode = Enum.UIFlexMode.Grow,
	},

	Size = UDim2.new(0, 0, 0, 20),
	AutomaticSize = Enum.AutomaticSize.Y
})

SetRule(".automatic-size-x", {
	AutomaticSize = Enum.AutomaticSize.X
})

SetRule(".automatic-size-y", {
	AutomaticSize = Enum.AutomaticSize.Y
})

SetRule(".automatic-size-xy", {
	AutomaticSize = Enum.AutomaticSize.XY
})

SetRule(".automatic-size-none", {
	AutomaticSize = Enum.AutomaticSize.None
})

SetRule(".button-container", {
	["::UIPadding"] = {
		PaddingLeft = "$Padding",
		PaddingRight = "$Padding",
		PaddingTop = "$Padding",
		PaddingBottom = "$Padding",
	},
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},

	BackgroundColor3 = "$ContainerColor",
	Size = UDim2.fromScale(1, 0)
})

SetRule(".list-horizontal", {
	["::UIListLayout"] = {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		Padding = "$Padding",
		SortOrder = Enum.SortOrder.LayoutOrder,
		-- VerticalFlex = Enum.UIFlexAlignment.SpaceEvenly,
		-- Wraps = true,
	},
})

-- SetRule(".textbox", {
-- 	-- Full width, fixed 200 px tall. Pasted data is long, so it shouldn't grow with its text.
-- 	Size = UDim2.new(1, 0, 0, 100),
-- 	AutomaticSize = Enum.AutomaticSize.None,
-- 	TextTruncate = Enum.TextTruncate.AtEnd,
-- 	TextYAlignment = Enum.TextYAlignment.Top
-- })

SetRule(".list-vertical", {
	["::UIListLayout"] = {
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		Padding = "$Padding",
		SortOrder = Enum.SortOrder.LayoutOrder,
		-- VerticalFlex = Enum.UIFlexAlignment.SpaceEvenly,
		-- Wraps = true,
	},
})

SetRule(".list-vertical-left-between", {
	["::UIListLayout"] = {
		FillDirection = Enum.FillDirection.Vertical,
		HorizontalAlignment = Enum.HorizontalAlignment.Left,
		-- Padding = "$Padding",
		SortOrder = Enum.SortOrder.LayoutOrder,
		VerticalFlex = Enum.UIFlexAlignment.SpaceBetween,
		-- Wraps = true,
		
	},
})

SetRule(".fill-xy", {
	Size = UDim2.fromScale(1, 1),
})

SetRule(".fill-x", {
	Size = UDim2.fromScale(1, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
})

SetRule(".fill-y", {
	Size = UDim2.fromScale(0, 1),
	AutomaticSize = Enum.AutomaticSize.X,
})

SetRule(".clear", {
	BackgroundTransparency = 1
})

SetRule(".timeline-bar", {
	["::UIPadding"] = {
		PaddingLeft = "$Padding",
		PaddingRight = "$Padding",
		PaddingTop = "$Padding",
		PaddingBottom = "$Padding",
	},
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},
	["::UIStroke"] = {
		Color = "$ButtonStrokeColor",
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	},

	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.new(0.5, 0, 0.5, 0),

	Size = UDim2.new(1, 0, 0, 5)
})

SetRule(".timeline-scroller", {
	["::UIPadding"] = {
		PaddingLeft = "$Padding",
		PaddingRight = "$Padding",
		PaddingTop = "$Padding",
		PaddingBottom = "$Padding",
	},
	["::UICorner"] = {
		CornerRadius = "$CornerRadius"
	},

	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.new(0, 0, 0.5, 0),
	Size = UDim2.new(0, 9, 0, 9),
	BackgroundColor3 = Color3.new(1, 1, 1)
})

SetRule(".timeline-container", {
	["::UIPadding"] = {
		PaddingTop = UDim.new(0, 7),
	},

	AutomaticSize = Enum.AutomaticSize.X,
	Size = UDim2.new(0, 0, 0, 20)
})

SetRule(".aspect-x", {
	["::UIAspectRatioConstraint"] = {	
		AspectType = Enum.AspectType.ScaleWithParentSize,
		DominantAxis = Enum.DominantAxis.Width
	},

	AutomaticSize = Enum.AutomaticSize.None,
	Size = UDim2.new(1, 0, 1, 0),
})

-- A square as wide as its parent. Both axes scale off the parent's width, so unlike aspect-x
-- it isn't capped by the parent's height.
SetRule(".square-x", {
	SizeConstraint = Enum.SizeConstraint.RelativeXX,
	AutomaticSize = Enum.AutomaticSize.None,
	Size = UDim2.fromScale(1, 1),
})

SetRule(".aspect-y", {
	["::UIAspectRatioConstraint"] = {
		AspectType = Enum.AspectType.ScaleWithParentSize,
		DominantAxis = Enum.DominantAxis.Height
	}
})

SetRule(".tile-dots", {
	ScaleType = Enum.ScaleType.Tile,
	TileSize = UDim2.fromOffset(8, 8),
	BackgroundTransparency = 1,
	ImageTransparency = .75,
	Size = UDim2.fromScale(1, 1),
	ResampleMode = Enum.ResamplerMode.Pixelated
})

SetRule(".radial-grid", {
	ScaleType = Enum.ScaleType.Crop,
	BackgroundTransparency = 1,
	ImageTransparency = .75,
	Size = UDim2.fromScale(1, 1),
	ResampleMode = Enum.ResamplerMode.Pixelated
})

SetRule(".clip", {
	ClipsDescendants = true
})

-- Centred so the zoom (a UIScale App adds) shrinks it towards the middle. App sets its Size:
-- the node window's size divided by the zoom, so once scaled it exactly fills the window.
SetRule(".sim-bounds", {
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5),
	BackgroundTransparency = 1
	-- BackgroundColor3 = Color3.fromRGB(151, 21, 21)
})

SetRule(".sim-container", {
	["::UIStroke"] = {
		Color = "$ContainerStrokeColor",
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	},
})

SetRule(".round", {
	["::UICorner"] = {
		CornerRadius = UDim.new(1, 0) 
	},
	["::UIStroke"] = {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = Color3.new(0.486275, 0.486275, 0.490196)
	},
	AutomaticSize = Enum.AutomaticSize.None,
	AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundColor3 = Color3.new(0.486275, 0.486275, 0.490196),
	BackgroundTransparency = 0.125,

	TextSize = 16,
	Font = Enum.Font.RobotoMono,  

	TextXAlignment = Enum.TextXAlignment.Center
})

-- Sized to fit its text on one line. Overrides .textlabel's full-width Size and wrapping, which
-- would otherwise squeeze the text into a narrow column; hence the higher priority.
SetRule(".rectangle", {
	-- ["::UICorner"] = {
	-- 	CornerRadius = UDim.new(0.1, 0)
	-- },
	["::UIStroke"] = {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = Color3.new(0.376471, 0.635294, 0.811765)
	},

	Size = UDim2.fromOffset(0, 0),
	AutomaticSize = Enum.AutomaticSize.XY,
	TextWrapped = false,

	TextSize = 16,
	Font = Enum.Font.RobotoMono,  

	AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundColor3 = Color3.new(0.137255, 0.384314, 0.486275),
	BackgroundTransparency = 0,

	TextXAlignment = Enum.TextXAlignment.Center
}).Priority = 4

SetRule(".missing-joint", {
	["::UIStroke"] = {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = Color3.new(0.8, 0.552941, 0.101961)
	},
	BackgroundColor3 = Color3.new(0.980392, 0.835294, 0.192157),
	TextColor3 = Color3.new(0.05098, 0.066667, 0.109804)
}).Priority = 5

SetRule(".left-justify", {
	TextXAlignment = Enum.TextXAlignment.Left
})

-- SetRule(".font-roboto-mono", {
-- 	Font = Font.new("Roboto Mono")
-- })

-- SetRule(".fs-20", {
-- 	TextSize = 20
-- })

-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------

return coreSheet