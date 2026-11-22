--!strict
-- Gives the "fit-scroll" style class its sizing. A ScrollingFrame with the class grows to fit the
-- Frame inside it, up to a cap, and scrolls past that. AutomaticSize ignores UISizeConstraint on a
-- ScrollingFrame, so the height has to be set from code. Styles only cover the rest (see
-- .fit-scroll in Markup/Styles), and must leave the scroller's Size alone, since a styled value
-- would override the one set here.
--
-- Markup:
--   <scrollingframe styles="[fit-scroll]">
--       <frame id="..."/>   -- put the content in here
--   </scrollingframe>
--
-- The cap is DEFAULT_MAX_HEIGHT, or the scroller's "MaxHeight" attribute if it has one.

const CollectionService = game:GetService("CollectionService")

const TroveModule = require("./Trove")

const TAG = "fit-scroll"
const DEFAULT_MAX_HEIGHT = 200

const FitScroll = {}

-- Sizes the scroller to its content Frame, which is measured instead of the canvas because the
-- canvas never measures less than the scroller itself, so it could grow but never shrink back
const function Bind(scroller: ScrollingFrame, content: Frame, trove: TroveModule.Trove)
	const function Fit()
		const maxHeight = scroller:GetAttribute("MaxHeight")
		const cap = if typeof(maxHeight) == "number" then maxHeight else DEFAULT_MAX_HEIGHT
		scroller.Size = UDim2.new(1, 0, 0, math.min(content.AbsoluteSize.Y, cap))
	end

	trove:Connect(content:GetPropertyChangedSignal("AbsoluteSize"), Fit)
	trove:Connect(scroller:GetAttributeChangedSignal("MaxHeight"), Fit)
	Fit()
end

-- The parser tags an element before building its children, so the content Frame may not be
-- there yet when the tag shows up
const function Watch(instance: Instance, trove: TroveModule.Trove)
	if not instance:IsA("ScrollingFrame") then
		return
	end

	const content = instance:FindFirstChildWhichIsA("Frame")
	if content then
		Bind(instance, content, trove)
		return
	end

	-- Connected directly rather than through trove:Connect, which returns its own connection type,
	-- so it can disconnect itself once the Frame arrives. The trove still cleans it up if it never does.
	local waiting: RBXScriptConnection
	waiting = instance.ChildAdded:Connect(function(child)
		if child:IsA("Frame") then
			waiting:Disconnect()
			Bind(instance, child, trove)
		end
	end)
	trove:Add(waiting)
end

-- Sizes every fit-scroll scroller, now and as more are made, until the trove is cleaned
function FitScroll.Start(trove: TroveModule.Trove)
	const scrollerTroves: { [Instance]: TroveModule.Trove } = {}

	const function Add(instance: Instance)
		const scrollerTrove = trove:Extend()
		scrollerTroves[instance] = scrollerTrove
		Watch(instance, scrollerTrove)
	end

	for _, instance in CollectionService:GetTagged(TAG) do
		Add(instance)
	end

	trove:Connect(CollectionService:GetInstanceAddedSignal(TAG), Add)
	trove:Connect(CollectionService:GetInstanceRemovedSignal(TAG), function(instance)
		const scrollerTrove = scrollerTroves[instance]
		if scrollerTrove then
			scrollerTroves[instance] = nil
			scrollerTrove:Clean()
		end
	end)
end

return FitScroll
