--!strict
-- Inline icons for the icon-text custom elements (see TagHandler):
--
--   <icon-textlabel>Hello, :check-sharp: world!</icon-textlabel>
--   <icon-textbutton id="play-forward">Play :play-sharp-fill:</icon-textbutton>
--   <icon-textbox icon="play-sharp" icon-end="x-sharp" placeholdertext="Search"/>
--
-- Roblox text can't hold images, so for labels and buttons whose text has a :name: shortcode the
-- element's own Text is left empty and its content is laid out as a wrapping row of children
-- instead: a TextLabel for each word and an ImageLabel for each icon. Shortcodes that aren't in Icons,
-- or have no id yet, stay as plain text.
--
-- A TextBox's text is typed by the user, so it can't hold icons. It takes an icon at its start
-- and/or end instead, through the icon and icon-end attributes.
--
-- Child elements of a label or button sit inline too, where they're written in the text:
--
--   <icon-textbutton>:keyframes-sharp: <b><textbox text="100"/>|240</b></icon-textbutton>
--
-- Rich text tags around a child don't apply to it, since it's its own element; style it directly.
--
-- Setting .Text, or calling IconText.SetText, rebuilds the row. Children the new text doesn't place
-- (it has no marker for them) go at the end of the row.

const Types = require(script.Parent.Types)
const Shared = require(script.Parent.Shared)

const IconText = {}

IconText.Icons = {
	play = "rbxassetid://112026295253404",
	pause = "rbxassetid://91126450970303",
	back = "rbxassetid://72953494575229",

	-- Keyline icons, named after their files without the "keyline-icons--" prefix
	-- An empty id shows the shortcode as plain text
	["check-sharp"] = "rbxassetid://82517354097050",
	["hourglass-end-sharp-fill"] = "rbxassetid://135120273320096",
	["hourglass-half-sharp-fill"] = "rbxassetid://124647047765051",
	["hourglass-sharp-fill"] = "rbxassetid://78189101953808",
	["hourglass-start-sharp-fill"] = "rbxassetid://121225003610211",
	["pause-sharp"] = "rbxassetid://122910302137640",
	["pause-sharp-fill"] = "rbxassetid://131168675779500",
	["play-sharp"] = "rbxassetid://114884235666529",
	["play-sharp-fill"] = "rbxassetid://116874545330850",
	["repeat-off-sharp-fill"] = "rbxassetid://130592933345687",
	["repeat-sharp"] = "rbxassetid://125115840488169",
	["rewind-sharp"] = "rbxassetid://114891489832960",
	["rewind-sharp-fill"] = "rbxassetid://112050995763194",
	["skip-forward-sharp"] = "rbxassetid://106369786830943",
	["skip-forward-sharp-fill"] = "rbxassetid://115307483007688",
	["step-backward-sharp"] = "rbxassetid://72608218387933",
	["step-forward-sharp"] = "rbxassetid://85792050253229",
	["stop-sharp"] = "rbxassetid://72654372925237",
	["stop-sharp-fill"] = "rbxassetid://110419881242493",
	["triangle-alert-sharp"] = "rbxassetid://110201426962610",
	["triangle-alert-sharp-fill"] = "rbxassetid://111743083979474",
	["triangle-sharp"] = "rbxassetid://129916886735054",
	["triangle-sharp-fill"] = "rbxassetid://101943230736764",
	["triangle-sharp-upsidedown"] = "rbxassetid://86277841745692",
	["x-sharp"] = "rbxassetid://97157358442960",
	["input-cursor-sharp"] = "rbxassetid://87771447087368",
	["server-closed-sharp"] = "rbxassetid://99672674837808",
	["server-open-sharp"] = "rbxassetid://97768034757308",
	["upload-sharp"] = "rbxassetid://115215773061446",
	["keyframes-sharp"] = "rbxassetid://79545295223942"
} :: { [string]: string }

const SHORTCODE = ":([%w_%-]+):"
-- Everything IconText adds to an element carries this tag, so a rebuild can find and remove it
const PART_TAG = "icon-text-part"
-- Space between an icon and the text next to it
const GAP = 4

-- Styles apply to the element, not the pieces inside it, so the pieces inherit these from it and
-- follow them when they change (e.g. a style tag added at runtime, or a hover transition).
-- Box styles (size, padding, stroke, background) stay on the element only
const SYNCED_PROPERTIES = {
	"FontFace",
	"TextSize",
	"TextColor3",
	"TextTransparency",
	"TextStrokeColor3",
	"TextStrokeTransparency",
	"LineHeight",
	"RichText",
	"TextXAlignment",
	"TextYAlignment",
	-- Not inherited, but decide whether the row wraps or cuts its text off (see BuildRow)
	"AutomaticSize",
	"TextTruncate",
}

-- Where the row sits follows the element's text alignment
const HORIZONTAL_ALIGNMENT = {
	[Enum.TextXAlignment.Left] = Enum.HorizontalAlignment.Left,
	[Enum.TextXAlignment.Center] = Enum.HorizontalAlignment.Center,
	[Enum.TextXAlignment.Right] = Enum.HorizontalAlignment.Right,
}

const VERTICAL_ALIGNMENT = {
	[Enum.TextYAlignment.Top] = Enum.VerticalAlignment.Top,
	[Enum.TextYAlignment.Center] = Enum.VerticalAlignment.Center,
	[Enum.TextYAlignment.Bottom] = Enum.VerticalAlignment.Bottom,
}

-- Text properties copied to the text pieces. Alignment is handled by the row instead
const PIECE_PROPERTIES = {
	"FontFace",
	"TextSize",
	"TextColor3",
	"TextTransparency",
	"TextStrokeColor3",
	"TextStrokeTransparency",
	"LineHeight",
}

-- kind is "text" (value is the text), "icon" (value is the image id) or "child" (value is the
-- child node's uniqueId). Text parts also keep the tags reopened before the word (prefix), the word
-- itself (body) and the tags closed after it (suffix), so a space can go inside those tags.
-- spaceAfter is whether whitespace followed the part in the source
type Part = {
	kind: string,
	value: string,
	prefix: string?,
	body: string?,
	suffix: string?,
	spaceAfter: boolean?,
}

-- The spaces between words live inside the word labels rather than in the layout's gaps, so
-- underlines, strikethroughs and highlights carry across them. Non-breaking, so the label keeps
-- the space's width instead of trimming it
const SPACE = "\u{00A0}"

local function GetIcon(name: any): string?
	if typeof(name) ~= "string" then
		return nil
	end

	const image = IconText.Icons[name:lower()]

	return if image and image ~= "" then image else nil
end

-- Splits the text into words and icons, so the row can wrap word by word like normal text and
-- keep icons on the line with the words around them.
--
-- Rich text tags are carried across the split: each word is wrapped in the tags open around it,
-- so "<b>two words</b>" becomes "<b>two</b>" and "<b>words</b>"
local function Split(text: string): ({ Part }, boolean)
	const parts: { Part } = {}
	local hasIcon = false

	-- Open rich text tags, as { open = "<b>", name = "b" }
	const openTags: { { open: string, name: string } } = {}
	-- The tags open where the current word started, so it can be reopened with them
	local wordPrefix = ""
	local word = ""
	-- Whether the word has anything besides tags, so a lone "</b>" doesn't make an empty piece
	local wordHasText = false

	local function currentPrefix(): string
		local prefix = ""

		for _, tag in openTags do
			prefix ..= tag.open
		end

		return prefix
	end

	local function flush()
		if wordHasText then
			local suffix = ""

			for i = #openTags, 1, -1 do
				suffix ..= `</{openTags[i].name}>`
			end

			table.insert(parts, { kind = "text", value = "", prefix = wordPrefix, body = word, suffix = suffix })
		end

		word = ""
		wordHasText = false
	end

	local function append(piece: string, isText: boolean)
		if word == "" then
			wordPrefix = currentPrefix()
		end

		word ..= piece
		wordHasText = wordHasText or isText
	end

	local i = 1
	const length = #text

	while i <= length do
		const char = text:sub(i, i)

		if char:match("%s") then
			flush()

			if #parts > 0 then
				parts[#parts].spaceAfter = true
			end

			i += 1
			continue
		end

		-- A child element's marker (see Shared.InlineMarker)
		if char == "\1" then
			const id, markerEnd = text:match(`^{Shared.INLINE_MARKER_PATTERN}()`, i)

			if id and tonumber(markerEnd) then
				flush()
				table.insert(parts, { kind = "child", value = id })
				hasIcon = true
				i = tonumber(markerEnd) :: number
				continue
			end
		end

		if char == "<" then
			const tagEnd = text:find(">", i, true)

			if tagEnd then
				const tag = text:sub(i, tagEnd)
				const closing = tag:match("^</%s*([%w]+)")
				const opening = tag:match("^<%s*([%w]+)")

				if closing then
					append(tag, false)

					-- Close the innermost matching tag
					for index = #openTags, 1, -1 do
						if openTags[index].name == closing then
							table.remove(openTags, index)
							break
						end
					end
				elseif opening and not tag:match("/>$") then
					append(tag, false)
					table.insert(openTags, { open = tag, name = opening })
				else
					-- Self-closing, like <br/>
					append(tag, true)
				end

				i = tagEnd + 1
				continue
			end
		end

		if char == ":" then
			const name, codeEnd = text:match(`^{SHORTCODE}()`, i)
			const image = GetIcon(name)

			-- Unknown names, and icons without an id yet, are left in the text as written
			if image and tonumber(codeEnd) then
				flush()
				table.insert(parts, { kind = "icon", value = image })
				hasIcon = true
				i = tonumber(codeEnd) :: number
				continue
			end
		end

		append(char, true)
		i += 1
	end

	flush()

	-- Each word carries the space after it, and a word right after an icon or child also carries
	-- the space before it, but only where the source has one, so "<textbox/>|240" stays joined.
	-- The spaces go inside the tags still open there, so "<u>two words</u>" underlines the space
	-- between them
	for index, part in parts do
		if part.kind ~= "text" then
			continue
		end

		const previous = parts[index - 1]
		const before = if previous and previous.kind ~= "text" and previous.spaceAfter then SPACE else ""
		const after = if part.spaceAfter and index < #parts then SPACE else ""

		part.value = `{part.prefix}{before}{part.body}{after}{part.suffix}`
	end

	return parts, hasIcon
end

local function Clear(node: Types.Node, object: GuiObject)
	for _, child in object:GetChildren() do
		if child:HasTag(PART_TAG) then
			child:Destroy()
		end
	end

	for _, property in SYNCED_PROPERTIES do
		const key = `icontext_{property}`

		if node.connections[key] then
			node.connections[key]:Disconnect()
			node.connections[key] = nil
		end
	end

	if node.connections["icontext_children"] then
		node.connections["icontext_children"]:Disconnect()
		node.connections["icontext_children"] = nil
	end
end

-- The uniqueId of the node an element was rendered from, from the tag the parser gives it
local function GetUniqueId(instance: Instance): string?
	for _, tag in instance:GetTags() do
		const uniqueId = tag:match("^rbmluniqueelement_(.+)$")

		if uniqueId then
			return uniqueId
		end
	end

	return nil
end

-- The value the element shows, which is the style rule's when one sets it. Reading the property
-- directly only gives the value set on the instance itself
local function Styled(object: GuiObject, property: string): any
	const ok, value = pcall(object.GetStyled, object, property)

	return if ok and value ~= nil then value else (object :: any)[property]
end

-- Calls sync now and whenever the element's text look changes, whether set directly or by a
-- style. The connections are kept in node.connections, so the parser disconnects them when the
-- node is cleared
local function KeepInSync(node: Types.Node, object: GuiObject, sync: () -> ())
	for _, property in SYNCED_PROPERTIES do
		const ok, styledSignal = pcall(object.GetStyledPropertyChangedSignal, object, property)
		const signal: RBXScriptSignal = if ok then styledSignal else object:GetPropertyChangedSignal(property)

		node.connections[`icontext_{property}`] = signal:Connect(sync)
	end

	sync()
end

local function MakeIcon(image: string): ImageLabel
	const icon = Instance.new("ImageLabel")
	icon.Image = image
	icon.BackgroundTransparency = 1
	icon.ScaleType = Enum.ScaleType.Fit
	icon:AddTag("inline-icon")
	icon:AddTag(PART_TAG)

	return icon
end

-- The tint attribute as a colour, e.g. tint="#ff8800". Nil when it's missing or not a valid hex
-- colour, so the styled text colour is used instead
local function GetTint(node: Types.Node): Color3?
	local tint = node.attributes["tint"]

	-- The parser turns all-digit values like "112233" into numbers
	if typeof(tint) == "number" then
		tint = string.format("%06d", tint)
	end

	if typeof(tint) ~= "string" then
		return nil
	end

	const ok, color = pcall(Color3.fromHex, tint)

	return if ok then color else nil
end

-- The colour the pieces use: the tint when there is one, otherwise the element's styled text colour
local function GetColor(node: Types.Node, element: GuiObject): Color3
	return GetTint(node) or Styled(element, "TextColor3")
end

-- Icons follow the text's size and colour
local function StyleIcon(icon: ImageLabel, node: Types.Node, element: GuiObject)
	const size = 2^math.round(math.log(Styled(element, "TextSize"), 2))

	icon.Size = UDim2.fromOffset(size, size)
	icon.ImageColor3 = GetColor(node, element)
	icon.ImageTransparency = Styled(element, "TextTransparency")
end

-- Whether the element cuts its text off with "..." (its TextTruncate, usually from the truncate
-- style). The row does that by shrinking its last run of text instead of wrapping
local function IsTruncating(object: GuiObject): boolean
	const truncate = Styled(object, "TextTruncate")

	return truncate ~= nil and truncate ~= Enum.TextTruncate.None
end

-- Joins each run of neighbouring words into one part, so the run can be cut off as a whole rather
-- than word by word. Each word's value already carries the space after it
local function MergeText(parts: { Part }): { Part }
	const merged: { Part } = {}

	for _, part in parts do
		const last = merged[#merged]

		if part.kind == "text" and last and last.kind == "text" then
			last.value ..= part.value
			last.spaceAfter = part.spaceAfter
		else
			table.insert(merged, table.clone(part))
		end
	end

	return merged
end

-- The Text each element was last given by BuildRow, so its own writes aren't mistaken for new
-- text. Weak keys, so destroyed elements drop out
const writtenText: { [Instance]: string } = setmetatable({}, { __mode = "k" }) :: any

-- Lays out a TextLabel's or TextButton's text, with its shortcodes as icons
local function BuildRow(node: Types.Node, object: GuiObject, text: string)
	const element = object :: any

	Clear(node, object)

	local parts, hasIcon = Split(text)

	-- Decided once per build, since it changes which pieces there are. The sync below rebuilds
	-- the row if it changes later
	const truncates = IsTruncating(object)

	if truncates then
		parts = MergeText(parts)
	end

	-- No icons and no tint: a normal text element, which truncates by itself. A tint still needs the row, because a style
	-- rule's colour takes priority over one set on the element directly
	if not hasIcon and not GetTint(node) then
		writtenText[object] = text
		element.Text = text
		return
	end

	writtenText[object] = ""
	element.Text = ""

	const layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	-- Words and icons on the same line share a centre line
	layout.ItemLineAlignment = Enum.ItemLineAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	-- No gap: the spaces are part of the words (see SPACE). Each label rounds its width up to a
	-- whole pixel, which can leave up to 1px past the end of its text, so the pieces overlap by
	-- that much to keep underlines and highlights joined
	layout.Padding = UDim.new(0, -1)
	-- Whether it wraps is decided in the sync below
	layout.Wraps = true
	layout:AddTag(PART_TAG)
	layout.Parent = object

	const pieces: { GuiObject } = {}
	-- Where each child element goes in the row, by its node's uniqueId
	const childOrders: { [string]: number } = {}
	-- The row's last run of text, which is the part that gets cut off when truncating
	local lastText: TextLabel? = nil

	for order, part in parts do
		local piece: GuiObject

		if part.kind == "child" then
			childOrders[part.value] = order
			continue
		elseif part.kind == "text" then
			const label = Instance.new("TextLabel")
			label.Text = part.value
			label.Size = UDim2.new()
			label.AutomaticSize = Enum.AutomaticSize.XY
			label.BackgroundTransparency = 1
			-- Text at the left edge, so any rounding slack is all on the right, where the overlap covers it
			label.TextXAlignment = Enum.TextXAlignment.Left
			label:AddTag("inline-text")
			label:AddTag(PART_TAG)
			piece = label
			lastText = label
		else
			piece = MakeIcon(part.value)
		end

		piece.LayoutOrder = order
		piece.Parent = object
		table.insert(pieces, piece)
	end

	-- Truncating: the last run of text shrinks to whatever room the rest of the row leaves, and
	-- cuts itself off with "..." when that's less than it needs. Icons and child elements keep
	-- their size. Destroyed with the label when the row is cleared
	if truncates and lastText then
		lastText.TextTruncate = Enum.TextTruncate.AtEnd

		const flex = Instance.new("UIFlexItem")
		flex.FlexMode = Enum.UIFlexMode.Shrink
		flex.Parent = lastText
	end

	-- Children are parented after the whole page has rendered, so they're placed as they arrive
	-- as well as now. One the text doesn't place goes at the end
	local function placeChild(child: Instance)
		if not child:IsA("GuiObject") or child:HasTag(PART_TAG) then
			return
		end

		const uniqueId = GetUniqueId(child)
		child.LayoutOrder = (uniqueId and childOrders[uniqueId]) or #parts + 1
	end

	for _, child in object:GetChildren() do
		placeChild(child)
	end

	node.connections["icontext_children"] = object.ChildAdded:Connect(placeChild)

	KeepInSync(node, object, function()
		-- Truncating was turned on or off (e.g. a style added at runtime), which needs different pieces
		if IsTruncating(object) ~= truncates then
			BuildRow(node, object, text)
			return
		end

		-- Only wrap when the element's width is fixed. When it sizes its own width, a wrapping
		-- row grows to all the width it's offered before it wraps, stretching the element across
		-- its whole parent, so it stays on one line and the element hugs its content instead.
		-- nowrap turns wrapping off either way
		const automaticSize = Styled(object, "AutomaticSize")
		const sizesOwnWidth = automaticSize == Enum.AutomaticSize.X or automaticSize == Enum.AutomaticSize.XY

		const nowrap = node.attributes["nowrap"]

		-- A truncating row stays on one line, which is what it cuts the text off to fit
		layout.Wraps = not truncates and not sizesOwnWidth and (nowrap == nil or nowrap == "false" or nowrap == false)

		layout.HorizontalAlignment = HORIZONTAL_ALIGNMENT[Styled(object, "TextXAlignment")] or Enum.HorizontalAlignment.Center
		layout.VerticalAlignment = VERTICAL_ALIGNMENT[Styled(object, "TextYAlignment")] or Enum.VerticalAlignment.Center

		for _, piece in pieces do
			if piece:IsA("TextLabel") then
				for _, property in PIECE_PROPERTIES do
					(piece :: any)[property] = Styled(object, property)
				end

				piece.TextColor3 = GetColor(node, object)
				piece.RichText = true
			elseif piece:IsA("ImageLabel") then
				StyleIcon(piece, node, object)
			end
		end
	end)
end

-- Puts the icon and icon-end icons inside a TextBox, with padding so the typed text clears them
local function BuildTextBox(node: Types.Node, object: GuiObject)
	Clear(node, object)

	const startImage = GetIcon(node.attributes["icon"])
	const endImage = GetIcon(node.attributes["icon-end"])

	if not startImage and not endImage then
		return
	end

	const padding = Instance.new("UIPadding")
	padding:AddTag(PART_TAG)
	padding.Parent = object

	const startIcon = startImage and MakeIcon(startImage)
	const endIcon = endImage and MakeIcon(endImage)

	-- The padding moves children too, so the icons are pushed back out into the space it makes
	if startIcon then
		startIcon.AnchorPoint = Vector2.new(1, 0.5)
		startIcon.Parent = object
	end

	if endIcon then
		endIcon.AnchorPoint = Vector2.new(0, 0.5)
		endIcon.Parent = object
	end

	KeepInSync(node, object, function()
		const space = Styled(object, "TextSize") + GAP

		if startIcon then
			StyleIcon(startIcon, node, object)
			startIcon.Position = UDim2.new(0, -GAP, 0.5, 0)
			padding.PaddingLeft = UDim.new(0, space)
		end

		if endIcon then
			StyleIcon(endIcon, node, object)
			endIcon.Position = UDim2.new(1, GAP, 0.5, 0)
			padding.PaddingRight = UDim.new(0, space)
		end
	end)
end

-- icon-imagelabel and icon-imagebutton: the element's own image is an icon from Icons, named by
-- its icon attribute or a shortcode in its text, e.g. <icon-imagebutton>:play-sharp:</icon-imagebutton>.
-- tint sets its colour; without one it keeps whatever ImageColor3 its styles give it
local function RenderImage(node: Types.Node, object: GuiObject)
	const element = object :: any

	local name = node.attributes["icon"]

	if typeof(name) ~= "string" then
		name = table.concat(node.textBlob, " "):match(SHORTCODE)
	end

	const image = GetIcon(name)

	if not image then
		warn(`{node.tag}: unknown icon "{name}"`)
		return
	end

	element.Image = image

	if element.ScaleType == Enum.ScaleType.Stretch then
		element.ScaleType = Enum.ScaleType.Fit
	end

	const tint = GetTint(node)

	if tint then
		element.ImageColor3 = tint
	end
end

-- node.render for the custom elements. Runs after the parser has set the element's text
function IconText.Render(node: Types.Node, object: GuiObject)
	if object:IsA("ImageLabel") or object:IsA("ImageButton") then
		RenderImage(node, object)
		return
	end

	-- Always on, so <b>, <font> and the rest work in these elements without asking for it
	const element = object :: any
	element.RichText = true

	if object:IsA("TextBox") then
		BuildTextBox(node, object)
		return
	end

	BuildRow(node, object, element.Text)

	-- Rebuild whenever code sets the element's Text, so element.Text = "..." works like on a
	-- normal label. Changes that match what BuildRow itself last wrote are skipped, which also
	-- covers signals that arrive late under deferred events. Kept in node.connections, so the
	-- parser disconnects it when the node is cleared
	node.connections["icontext_text"] = element:GetPropertyChangedSignal("Text"):Connect(function()
		if element.Text ~= writtenText[object] then
			BuildRow(node, object, element.Text)
		end
	end)
end

-- Changes the text of an icon-textlabel or icon-textbutton, rebuilding its icons. Setting the
-- element's Text does the same
function IconText.SetText(node: Types.Node, text: string)
	if node.element and not node.element:IsA("TextBox") then
		BuildRow(node, node.element, text)
	end
end

return IconText
