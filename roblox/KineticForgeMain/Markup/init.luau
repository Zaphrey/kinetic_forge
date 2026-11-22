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
<frame id="scrubber-tracker" height="100%" width="100%" styles="[clear]" zindex="10"/>
<scrollingframe id="main-container" styles="[main-container, container, list-vertical-main]">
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
	</frame>
	
	
	<imagelabel styles="divider" image="rbxassetid://103182112884426"/>


	<frame styles="[container, fill-x, list-vertical, layer]">
		<icon-textlabel id="status" styles="[container, layer]">
			:server-closed-sharp: Not connected; connect to import Blender animations
		</icon-textlabel>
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
			<imagelabel styles="divider" image="rbxassetid://103182112884426"/>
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
				<imagelabel styles="divider" image="rbxassetid://103182112884426"/>
				<frame styles="[container, scroll-container]">
					<scrollingframe styles="[clear, fit-scroll]">
						<frame id="keyframe-warnings"/>
					</scrollingframe>
				</frame>			
				<textbutton id="apply-keyframes" styles="[]">
					Apply Keyframes
				</textbutton>
			</frame>
		</frame>
	</frame>


	<imagelabel styles="divider" image="rbxassetid://103182112884426"/>


	<frame id="animation-section" styles="[container, fill-x, list-vertical, layer]">
		<textlabel id="preview-status" styles="[container, layer]">
			Animations
		</textlabel>
		<imagelabel styles="divider" image="rbxassetid://103182112884426"/>
		<frame styles="[container, scroll-container]">
			<scrollingframe styles="[clear, fit-scroll]">
				<frame id="animation-selectors">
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
			</scrollingframe>
		</frame>	
	</frame>


	<imagelabel styles="divider" image="rbxassetid://103182112884426"/>


	<frame id="upload-section" styles="[container, fill-x, list-vertical, layer, automatic-size-, disabled]">
		<icon-textlabel id="preview-status" styles="[container, layer]">
			:input-cursor-sharp: Preview an animation to upload
		</icon-textlabel>
		<frame styles="[list-horizontal, fill-x, clear, container]">
			<frame styles="[list-horizontal-no-padding, flex-shrink, limit-flex, clear]" width="56px">
				<icon-textbutton id="anim-loop" styles="[flex]">
					:repeat-sharp:
				</icon-textbutton>
				<icon-textbutton id="anim-stop" styles="[flex]">
					:stop-sharp:
				</icon-textbutton>
			</frame>
			<frame styles="[list-horizontal-no-padding, flex-grow, limit-flex, clear]">
				<icon-textbutton id="anim-step-backwards" styles="[flex]">
					:step-backward-sharp:
				</icon-textbutton>
				<icon-textbutton id="anim-play-backwards" styles="[flex]">
					:rewind-sharp:
				</icon-textbutton>
				<icon-textbutton id="anim-start-pause" styles="[flex]">
					:play-sharp:
				</icon-textbutton>
				<icon-textbutton id="anim-play-forwards" styles="[flex]">
					:play-sharp:
				</icon-textbutton>
				<icon-textbutton id="anim-step-forwards" styles="[flex]">
					:step-forward-sharp:
				</icon-textbutton>
			</frame>
			<frame styles="[list-horizontal-no-padding, fit-content, clear]">
				<icon-textlabel id="keyframe-counter" styles="[fit-content, keyframe-counter]">
					:keyframes-sharp: <textbox id="frame-box" styles="[bold]">100</textbox><b>|<textlabel id="frame-total", styles="[bold]">100</textlabel></b> 
				</icon-textlabel>
			</frame>
		</frame>
		<frame id="scrubber-container" styles="[container-no-padding]" height="50px" width="100%">
			<frame id="keyframe-density" styles="[container-no-padding, keyframe-container]" height="100%-20px" width="100%-20px">
				 
			</frame> 
			<textbutton id="scrubber" styles="[scrubber-list]" width="20px" height="100%" zindex="3"> 
				<icon-imagelabel icon="triangle-sharp-upsidedown" styles="[scrubber-triangle]" zindex="4"/>
				<frame styles="[scrubber-line, flex-grow]" zindex="4"/>
				<icon-imagelabel icon="triangle-sharp-fill" styles="[scrubber-triangle]" zindex="4"/>
			</textbutton>
			<textbutton id="scrubber-button" backgroundtransparency="1" height="100%" width="100%" zindex=4/>
		</frame>
		<imagelabel styles="divider" image="rbxassetid://103182112884426"/>
		<frame id="" styles="[list-horizontal, fill-x, clear]">
			<textbox id="anim-name-box" styles="[fill-x, container, layer, flex]" placeholdertext="Animation Name" text=""/>
			<icon-textbutton id="upload-button" styles="[min-size]">
				:upload-sharp: Upload Animation
			</icon-textbutton>
		</frame>
		<icon-textlabel id="overwrite-disclaimer" styles="[container, textlabel, hidden]" tint="#F58A07">
			:triangle-alert-sharp: <b>An animation already exists under this name and will be overwritten.</b>
		</icon-textlabel> 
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
