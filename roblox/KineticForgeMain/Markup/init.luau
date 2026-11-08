--!strict
--!optimize 2
--!native

local Types = require(script.Parent.UIParser.Types) 
local Shared = require(script.Parent.UIParser.Shared)
local Styles = require(script.Styles) 

const toReplace: { [string]: string } = {

}

const functions: { [string]: Types.InjectableFunction } = {
	-- onclick = function(object, document)
	-- 	if object.element then
	-- 		const canvas = object.element:FindFirstAncestorWhichIsA("CanvasGroup")

	-- 		if canvas then
	-- 			canvas:Destroy() 
	-- 		end
			
	-- 		task.wait()
	-- 	end 
	-- end	
}

local markup = [[
<scrollingframe id="main-container" styles="[main-container, container, list-vertical]">
	<frame styles="[container, list-vertical, fill-x, layer]">
		<textlabel styles="[container, layer]">
			Automatically generate a skeleton for any rigid body assembly
		</textlabel>
		<textlabel id="detected-assemblies">
			Detected assemblies: 0
		</textlabel>
		<textbutton id="generate-skeleton-button" styles="[disabled]">
			Generate Skeleton
		</textbutton>
		<textbutton id="reset-pose-button" styles="[disabled, flex]">
			Reset Pose
		</textbutton>
	</frame>
	<frame styles="divider"/>
	<frame styles="[container, fill-x, list-vertical, layer]">
		<textlabel id="status" styles="[container, layer]">
			Not connected; connect to import Blender animations
		</textlabel>
		<frame styles="[container-no-padding-stroke, fill-x, list-horizontal, layer]"> 
			<textbutton id="connect" styles="[flex-box-grow]">
				Connect to Server
			</textbutton>
			<frame styles="[container-no-padding-stroke, flex-box-grow, list-horizontal]">
				<textlabel styles="[container, flex-box-shrink, automatic-size-xy]">
					Port:
				</textlabel>
				<textbox id="port" styles="[container, flex-box-grow, automatic-size-xy]" placeholdertext="8080" text="">
					
				</textbox>
			</frame>
		</frame>
		<frame id="connected-content" styles="[container-no-padding-stroke, clear, list-vertical, fill-x, hidden]">
			<frame styles="divider"/>
			<textbutton id="sync-keyframes" styles="[]">
				Sync Keyframes
			</textbutton>
			<frame id="node-window" styles="[sim-container, square-x, clip, layer, hidden]">  
				<imagelabel zindex=0 styles="[container-no-padding, tile-dots]" image="rbxassetid://71405956484886"/> 
				<imagelabel zindex=0 styles="[container-no-padding, radial-grid]" image="rbxassetid://76018660382865"/> 
				<frame zindex=10 id="sim-bounds" styles="[container-no-padding, sim-bounds]"/>

				<frame zindex=10 styles="[fill-xy, clear, list-vertical-left-between]">
					<frame zindex=10 styles="[container-no-stroke, clear, automatic-size-xy]">
						<textlabel id="assembly-name" styles="[container, assembly-name]">

						</textlabel>
					</frame>
					<frame zindex=10 styles="[container-no-stroke, clear, automatic-size-xy]">
						<textlabel id="assembly-label" styles="[container, assembly-name]">

						</textlabel>
					</frame>
				</frame>
			</frame>
			<frame id="animation-interface", styles="[container-no-padding-stroke, clear, list-vertical, fill-x, hidden]">
				<frame styles="divider"/>
				<frame id="keyframe-warnings" styles="[list-vertical, clear, automatic-size-y, fill-x]">
				</frame>
				<textbutton id="apply-keyframes" styles="[]">
					Apply Keyframes
				</textbutton>
			</frame>
		</frame>
	</frame>
	<frame styles="divider"/>
	<frame id="animation-section" styles="[container, fill-x, list-vertical, layer]">
		<textlabel id="preview-status" styles="[container, layer]">
			Animations
		</textlabel>
		<frame styles="divider"/>
		<frame id="animation-selectors" styles="[list-vertical, fill-x, clear]">
			<textbutton styles="[left-justify]">
				Animation
			</textbutton>
			<textbutton styles="[left-justify]">
				Animation
			</textbutton>
			<textbutton styles="[left-justify]">
				Animation
			</textbutton>
			<textbutton styles="[left-justify]">
				Animation
			</textbutton>
		</frame>
	</frame>
	<frame styles="divider"/>
	<frame id="upload-section" styles="[container, fill-x, list-vertical, layer, disabled]">
		<textlabel id="preview-status" styles="[container, layer]">
			Preview an animation to upload
		</textlabel>
		<frame styles="[list-vertical, fill-x, clear, container]">
			<frame styles="[list-horizontal, fill-x, clear, timeline-container]">
				<frame styles="[flex, timeline-bar, clear]">
					<frame id="scrubber" styles="timeline-scroller"/>
				</frame>
			</frame>
			<frame styles="[list-horizontal, fill-x, clear]">
				<textbutton id="play-backward" styles="[flex]">
					Play Backward
				</textbutton>
				<textbutton id="pause" styles="[flex]">
					Pause
				</textbutton>
				<textbutton id="play-forward" styles="[flex]">
					Play Forward
				</textbutton>
			</frame>
		</frame>
		<textbutton id="upload-button" styles="[]">
			Upload Animation
		</textbutton>
	</frame>
</scrollingframe>
]]

for replace, with in toReplace do
	markup = markup:gsub(`%%{replace}%%`, with)
end

return {
	markup = markup,
	functions = functions,
	styles = Styles
}
