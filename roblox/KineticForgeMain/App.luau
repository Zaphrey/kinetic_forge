--!strict
--!native
--!optimize 2
-- The plugin itself. KineticForgeMain starts it, and starts it again from fresh copies of
-- the modules whenever their code changes, so everything it makes must go in the Trove it's
-- given. KineticForgeMain cleans that Trove up, even when starting fails partway through.
local AnimationClipProvider = game:GetService("AnimationClipProvider")
local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local KeyframeSequenceProvider = game:GetService("KeyframeSequenceProvider")
local MarketplaceService = game:GetService("MarketplaceService")
const Selection = game:GetService("Selection")
const RunService = game:GetService("RunService")
local StudioService = game:GetService("StudioService")
 
-- local Simulation = require("./Simulation")
local DBVH = require("./DBVH")
const KeyframeData = require("./KeyframeData")
const SequencePlayer = require("./SequencePlayer")
const Skeleton = require("./Skeleton")
const Types = require("./UIParser/Types")
const PluginTypes = require("./Types") 
const TroveModule = require("./Trove")
const RBXMLParser = require("./UIParser")  
const RBXML_DOCUMENT = require("./Markup")
local Simulation = require("./Simulation")

const HOME_ADDRESS = "http://localhost"

type Assembly = PluginTypes.Assembly

return function(_plugin: Plugin, widget: DockWidgetPluginGui, button: PluginToolbarButton, Trove: TroveModule.Trove)
    const connectedSignal = Trove:Add(Instance.new("BindableEvent"))
    const disconnectedSignal = Trove:Add(Instance.new("BindableEvent"))
    const previewLoadedSignal = Trove:Add(Instance.new("BindableEvent"))
    const previewUnloadedSignal = Trove:Add(Instance.new("BindableEvent"))

    local animationData: KeyframeData.Animation? = nil
    -- The preview that's playing, so starting another one can stop it first
    local activePreview: TroveModule.Trove? = nil
    -- The clip and rig last previewed, which Reset Pose puts back on the first frame
    local previewSequence: KeyframeSequence? = nil
    local previewAssembly: Assembly? = nil
    local activeTrack: AnimationTrack? = nil
    local keyframeData: { any }? = nil

    const function BuildUI(documentSource: Types.DocumentSource): (Types.Document, RBXMLParser.Page)
        -- Build main UI
        if documentSource.styles then
            -- An earlier run that wasn't cleaned up can leave its link and sheet behind. With more
            -- than one link it's undefined which sheet applies, so clear them before adding ours.
            for _, descendant in widget:GetDescendants() do
                if descendant:IsA("StyleLink") then
                    descendant:Destroy()
                end
            end

            for _, child in widget:GetChildren() do
                if child:IsA("StyleSheet") and child.Name == documentSource.styles.Name then
                    child:Destroy()
                end
            end

            const styles = Trove:Add(documentSource.styles:Clone())
            styles.Parent = widget

            const styleLink = Trove:Add(Instance.new("StyleLink"))
            styleLink.StyleSheet = styles
            styleLink.Parent = widget
        end

        const document = RBXMLParser.ParseDocument(documentSource)
        const content = RBXMLParser.Render(document)

        for _, element in content.rendered do
            Trove:Add(element) 
            element.Parent = widget
        end

        return document, content
    end

    const _DOCUMENT, PAGE = BuildUI(RBXML_DOCUMENT)

     const function GetElement<T>(elementName: string): T
        const element = (PAGE.GetObjectById(elementName) :: Types.Node).element :: any?

        assert(element ~= nil)

        return element :: T
    end

    const playForward = GetElement("play-forward") :: TextButton
    const playBackward = GetElement("play-backward") :: TextButton
    const pause = GetElement("pause") :: TextButton
    const scrubber = GetElement("scrubber") :: Frame
    -- const importKeyframes = GetElement("import-keyframes-button") :: TextButton
    -- const databox = GetElement("data-box") :: TextBox
    const generateSkeleton = GetElement("generate-skeleton-button") :: TextButton
    const connectionStatus = GetElement("status") :: TextLabel
    const connectButton = GetElement("connect") :: TextButton
    const portLabel = GetElement("port") :: TextBox
    const nodeWindow = GetElement("node-window") :: Frame 
    const connectedContent = GetElement("connected-content") :: Frame
    const syncKeyframesButton = GetElement("sync-keyframes") :: TextButton 
    const assemblyName = GetElement("assembly-name")  :: TextLabel
    const assemblyLabel = GetElement("assembly-label")  :: TextLabel
    const simulationBounds = GetElement("sim-bounds")  :: Frame
    const applyKeyframesButton = GetElement("apply-keyframes") :: TextButton
    const warningLabelNode = PAGE.GetObjectById("keyframe-warnings") :: Types.Node
    const warningLabelContainer = GetElement("keyframe-warnings") :: Frame
    const animationInterface = GetElement("animation-interface") :: Frame

    const previewSection = GetElement("upload-section") :: Frame
    const previewStatus = GetElement("preview-status") :: TextLabel
    const uploadButton = GetElement("upload-button") :: TextButton

    const animationSelectorNodes = PAGE.GetObjectById("animation-selectors") :: Types.Node

    -- Done with preliminaries ---------------------------------------------------------------------------------------------------------------------------------------------------------------
    const trovePoll = Trove:Extend()
    const troveSimulation = Trove:Extend()
    local connected = false
    local port = 8080

    -- _DOCUMENT.Functions["selectAnimation"] = function(animationId: number)
    --     previewSequence = KeyframeSequenceProvider:GetKeyframeSequenceAsync(`rbxassetid://{animationId}`)

    --     previewLoadedSignal:Fire()
    -- end

    -- Names of the objects in the last synced animation, which a rig needs a joint for each of.
    -- nil until keyframes have been synced.
    local syncedObjects: { string }? = nil

    const function GetSelectedAssemblies(): { Model }
        const selected: { Model } = {}

        for _, object in Selection:Get() do
            -- Any model with at least one part directly inside it, whatever else it holds.
            -- Skeleton.Generate only rigs a model's direct children, so nested parts don't count.
            if object:IsA("Model") and object:FindFirstChildWhichIsA("BasePart") then
                table.insert(selected, object)
            end
        end

        return selected
    end

     -- The one selected model, if it's a valid rig for the synced keyframes. Otherwise nil and why.
    const function GetSelectedRig(): (Assembly?, { string })
        const assemblies = GetSelectedAssemblies() 

        if #assemblies == 0 then
            return nil, {"No Assemblies Selected"}
        elseif #assemblies > 1 then
            return nil, {"Too Many Assemblies: 1 Max"}
        end

        return KeyframeData.ValidateRig(assemblies[1], syncedObjects)
    end

    const function UpdateApplyButton()
        animationInterface:RemoveTag("hidden")
        -- warningLabelContainer:RemoveTag("hidden")

        const rig, warnings = GetSelectedRig()

        warningLabelContainer:ClearAllChildren()
        const bodyNames: { [string]: TextLabel } = {}

        for _, v in simulationBounds:GetChildren() do
            -- print(v)
            if not v:IsA("TextLabel") then
                continue
            end

            v:RemoveTag("missing-joint")
            bodyNames[v.Name] = v
        end

        if #warnings > 0 then
            -- print(bodyNames)
            for _, warning in warnings do
                const node = RBXMLParser.CreateDocumentNode({ 
                    tag = "textlabel", 
                    innerText = `⚠️ {warning}`, 
                    attributes = { 
                        styles = { "container" }, 
                    }
                }, _DOCUMENT)

                PAGE.InsertEnd(warningLabelNode, node)

                const replaced = warning:gsub("Missing Joint: ", "")
                -- print(replaced, bodyNames[replaced])

                if bodyNames[replaced] then
                    bodyNames[replaced]:AddTag("missing-joint")
                end
            end
        end

        if rig then
            applyKeyframesButton:RemoveTag("disabled")
            applyKeyframesButton.Text = "Apply Keyframes"
            -- applyKeyframesButton:AddTag("disabled")
            -- applyKeyframesButton.Text = reason or "Invalid Rig"
        else
            applyKeyframesButton:AddTag("disabled")
        end
    end

    -- Moves the scrubber with the track every frame, until the preview is cleaned up. TimePosition
    -- doesn't fire a changed signal as the track plays, so it has to be polled.
    const function FollowTrack(preview: TroveModule.Trove, track: AnimationTrack)
        preview:Connect(RunService.RenderStepped, function()
            -- Length is 0 until the clip has loaded
            if track.Length > 0 then
                scrubber.Position = UDim2.new(track.TimePosition / track.Length, 0, 0.5, 0)
            end 
        end)
    end

    const function OnWidgetToggled()
        widget.Enabled = not widget.Enabled
    end 

    -- Greys out and blocks the button through the "disabled" style
    const function SetButtonEnabled(id: string, conditionName: string, enabled: boolean)
        const node = PAGE.GetObjectById(id)
        const element = node and node.element

        if not element then
            return
        end

        -- print(conditionName, typeof(conditionName), enabled)
        element:SetAttribute(`active_{conditionName:lower()}`, enabled)

        local allAttributesActive = true

        for attribute, active in element:GetAttributes() do
            if attribute:sub(1, 6) == "active" and not active then
                allAttributesActive = false
                break
            end
        end

        if allAttributesActive then
            element:RemoveTag("disabled")
        else
            element:AddTag("disabled")
        end
    end

    const function UpdateAnimationsList()
        const userId = StudioService:GetUserId()

        if userId == 0 then
            return
        end

        const ids: { { animationId: number, animationName: string } } = {}

        local success, pages = xpcall(function(...)
            return AnimationClipProvider:GetAnimationsAsync(userId)
        end, function(err)
            warn(err)
        end)

        if not success then
            return
        end

        while true do
            for _, assetId in pages:GetCurrentPage() do
                const info = MarketplaceService:GetProductInfoAsync(assetId, Enum.InfoType.Asset)
                table.insert(ids, {
                    animationId = assetId,
                    animationName = info.Name
                })
            end

            if pages.IsFinished then break end
            pages:AdvanceToNextPageAsync()
        end

        -- AnimationClipProvider
        for _, data in ids do
            const node = RBXMLParser.CreateDocumentNode({ 
                tag = "textbutton", 
                innerText = data.animationName, 
                attributes = { 
                    styles = { "left-justify" }, 
                },
                eventHandlers = {
                    mousebutton1click = function()
                        const success, sequence = pcall(function()
                            return KeyframeSequenceProvider:GetKeyframeSequenceAsync(`rbxassetid://{data.animationId}`)
                        end)

                        if not success then
                            warn(sequence)
                            return
                        end

                        
                        sequence.Name = data.animationName
                        
                        const assembly = GetSelectedRig()

                        if not assembly then
                            warn("Select one rig with a generated skeleton to play the keyframes on.")
                            return
                        end

                        if activePreview then
                            activePreview:Destroy()
                        end

                        activePreview, activeTrack = SequencePlayer.LoadSequence(sequence, assembly, Trove)

                        -- print(activeTrack.Length)

                        previewSequence = sequence

                        -- previewLoadedSignal:Fire()

                        previewAssembly = assembly
                        SetButtonEnabled("reset-pose-button", "preview", true)

                        if activeTrack and activePreview then
                            FollowTrack(activePreview, activeTrack)
                        end

                        task.defer(function()
                            previewLoadedSignal:Fire()
                        end)
                    end
                }
                },
                _DOCUMENT
            )
            task.defer(function()
                PAGE.InsertEnd(animationSelectorNodes, node)
            end)
        end

        if animationSelectorNodes.element then
            animationSelectorNodes.element:ClearAllChildren()
        end
    end

    Trove:Connect(connectButton.MouseButton1Click, function()
        if connected then
            trovePoll:Clean()
            return
        end

        connectButton:AddTag("disabled")

        port = tonumber(portLabel.Text) or 8080

        local running = true

        trovePoll:Add(function()
            running = false
        end)

        task.spawn(function()
            while running do
                if not connected then
                    connectionStatus.Text = "Connecting..."
                end

                const success = pcall(HttpService.RequestAsync, HttpService, {
                    Url = `{HOME_ADDRESS}:{port}`,
                    Method = "GET"
                })

                if not success then
                    connectionStatus.Text = "Failed to Establish Connection"
                    task.wait(2)

                    break
                elseif success then
                    if not connected then
                        connected = true
                        connectedSignal:Fire()
                    else
                        UpdateAnimationsList()
                        task.wait(1) 
                    end
                end
                -- if success then
                --     print(body)
                -- else
                --     print(body)
                -- end
            end

            connected = false
            disconnectedSignal:Fire()
        end)
    end)


    Trove:Connect(connectedSignal.Event, function()
        connectButton:RemoveTag("disabled")
        connectButton.Text = "Disconnect"
        connectionStatus.Text = "Connected"
        connectedContent:RemoveTag("hidden")
        animationInterface:AddTag("hidden")
        -- warningLabelContainer:AddTag("hidden")
        
        if keyframeData ~= nil then
            nodeWindow:RemoveTag("hidden")
            Simulation.InitWindow(troveSimulation, PAGE, _DOCUMENT, syncedObjects or {})
            task.defer(UpdateApplyButton) 
        end
    end)

    Trove:Connect(disconnectedSignal.Event, function()
        connectButton:RemoveTag("disabled")
        connectButton.Text = "Connect To Server"
        connectionStatus.Text = "Not Connected"
        connectedContent:AddTag("hidden")
        troveSimulation:Clean()
    end)

    Trove:Connect(previewLoadedSignal.Event, function()
        -- print(previewSequence)
        if not previewSequence then
            return
        end

        previewSection:RemoveTag("disabled")
        -- previewSection:RemoveTag("hidden")

        previewStatus.Text =`Previewing: {previewSequence.Name}`
    end)

    Trove:Connect(previewUnloadedSignal.Event, function()
        previewStatus.Text = "Preview an animation to upload"
        previewSection:AddTag("disabled")
        -- previewSection:AddTag("hidden")
    end)
    
    Trove:Connect(uploadButton.MouseButton1Click, function(...): ...any
        if not previewSequence then
            return
        end

        previewSequence.Parent = workspace.CurrentCamera
        const previousSelection = Selection:Get()

        Selection:Set({previewSequence})

        _plugin:SaveSelectedToRoblox()

        task.delay(1, function()
            Selection:Set(previousSelection)
        end)
    end)

    Trove:Connect(syncKeyframesButton.MouseButton1Click, function()
        if not connected then
            return
        end

        const success, response = pcall(HttpService.RequestAsync, HttpService, {
            Url = `{HOME_ADDRESS}:{port}/keyframes`,
            Method = "GET"
        })

        if success then
            const body = HttpService:JSONDecode(response.Body)
            keyframeData = body
            syncedObjects = body.objects

            assemblyName.Text = body.collection
            assemblyLabel.Text = `{#body.collection} keyframed elements`
            
            nodeWindow:RemoveTag("hidden")

            Simulation.InitWindow(troveSimulation, PAGE, _DOCUMENT, body.objects)

            -- applyKeyframesButton:RemoveTag("hidden")
            -- warningLabelContainer:RemoveTag("hidden")
            
            task.defer(UpdateApplyButton) 
        end
    end)

    -----------

    const function OnSelectionChanged()
        const selected = GetSelectedAssemblies()

        -- Generating rigs every selected assembly, but importing only applies to one
        SetButtonEnabled("generate-skeleton-button", "selected", #selected > 0)
        SetButtonEnabled("import-keyframes-button", "selected", #selected == 1)
        SetButtonEnabled("import-keyframes-button", "animationdata", animationData ~= nil)
        SetButtonEnabled("reset-pose-button", "preview", previewSequence ~= nil)

        const detected = PAGE.GetObjectById("detected-assemblies")
        const detectedElement = detected and detected.element

        if detectedElement and detectedElement:IsA("TextLabel") then
            detectedElement.Text = `Detected assemblies: {#selected}`
        end

        -- Recheck the rig whenever the selection changes, not just when keyframes are synced
        task.defer(UpdateApplyButton) 
    end

    Trove:Connect(generateSkeleton.MouseButton1Click, function(...): ...any
        const assemblies = GetSelectedAssemblies()

        for _, assembly in assemblies do
            Skeleton.Generate(assembly)
        end

        -- Generating can turn the selection into a valid rig
        task.defer(UpdateApplyButton) 
    end)

    -- Trove:Connect(databox:GetPropertyChangedSignal("Text"), function(...): ...any
    --     -- Text also changes when the box is cleared, which isn't data to decode
    --     if databox.Text == "" then
    --         return 
    --     end

    --     const s, result = xpcall(KeyframeData.Decode, function(err)
    --         databox.Text = ""
    --         -- No point in sending errors to the output, they get swallowed on live instances.
    --         -- TODO: Add a disclaimer box if the user tries to input invalid data
    --     end, databox.Text)

    --     -- Only keep the data here. Which rig it plays on is decided when Import Keyframes is
    --     -- clicked, so it can be applied to any rig, including copies selected later.
    --     animationData = if s then result else nil
    --     SetButtonEnabled("import-keyframes-button", "animationdata", animationData ~= nil)
    -- end)


    -- Trove:Connect(importKeyframes.MouseButton1Click, function(...): ...any
    --     const data = animationData
    --     if not data then
    --         return
    --     end

    --     const assembly = GetSelectedRig()
    --     if not assembly then
    --         warn("Select one rig with a generated skeleton to play the keyframes on.")
    --         return
    --     end

    --     const sequence = KeyframeData.ApplyAnimationDataToAssembly(data, assembly)
    --     KeyframeData.CheckRig(data, assembly)

    --     -- Otherwise every click adds another stepping loop on top of the last. Cleaning it up also
    --     -- puts the rig it was playing on back in its rest pose, even when that's a different rig.
    --     if activePreview then
    --         activePreview:Destroy()
    --     end

    --     activePreview, activeTrack = SequencePlayer.LoadSequence(sequence, assembly, Trove)
    --     previewSequence = sequence
    --     previewAssembly = assembly
    --     SetButtonEnabled("reset-pose-button", "preview", true)

    --     if activeTrack and activePreview then
    --         FollowTrack(activePreview, activeTrack)
    --     end
    -- end)

    Trove:Connect(applyKeyframesButton.MouseButton1Click, function(...): ...any
        const s, result = xpcall(KeyframeData.Decode, function(err)
            print(err)
        end, keyframeData :: any)

        -- Only keep the data here. Which rig it plays on is decided when Import Keyframes is
        -- clicked, so it can be applied to any rig, including copies selected later.
        animationData = if s then result else nil

        const data = animationData

        if not data then
            return
        end

        const assembly = GetSelectedRig()
        if not assembly then
            warn("Select one rig with a generated skeleton to play the keyframes on.")
            return
        end

        const sequence = KeyframeData.ApplyAnimationDataToAssembly(data, assembly)
        KeyframeData.CheckRig(data, assembly)

        -- Otherwise every click adds another stepping loop on top of the last. Cleaning it up also
        -- puts the rig it was playing on back in its rest pose, even when that's a different rig.
        if activePreview then
            activePreview:Destroy()
        end

        activePreview, activeTrack = SequencePlayer.LoadSequence(sequence, assembly, Trove)
        previewSequence = sequence

        previewLoadedSignal:Fire()

        previewAssembly = assembly
        SetButtonEnabled("reset-pose-button", "preview", true)

        if activeTrack and activePreview then
            FollowTrack(activePreview, activeTrack)
        end

        
    end)

    const resetPose = (PAGE.GetObjectById("reset-pose-button") :: Types.Node).element :: TextButton

    -- Puts the previewed rig back on the animation's first frame, by holding the clip at time 0.
    -- Setting joints directly doesn't move anything in Edit mode, and neither does stepping
    -- the Animator with nothing playing.
    Trove:Connect(resetPose.MouseButton1Click, function(...): ...any
        const sequence, assembly = previewSequence, previewAssembly
        if not sequence or not assembly then
            return
        end

        -- Stop the preview first, or its next step would pose the pieces again
        if activePreview then 
            activePreview:Destroy()
        end

        activePreview, activeTrack = SequencePlayer.ShowFirstFrame(sequence, assembly, Trove)

        if activeTrack and activePreview then
            FollowTrack(activePreview, activeTrack)
        end
    end)
    
    Trove:Connect(Selection.SelectionChanged, OnSelectionChanged)
    Trove:Connect(button.Click, OnWidgetToggled)

    -- Show the current selection straight away, rather than after it next changes
    OnSelectionChanged()
    UpdateAnimationsList()

    Trove:Connect(playForward.MouseButton1Click, function(...): ...any
        print(activeTrack)
        if activeTrack then
            activeTrack:AdjustSpeed(1)
        end
    end)

    Trove:Connect(pause.MouseButton1Click, function(...): ...any
        print(activeTrack)
        if activeTrack then
            activeTrack:AdjustSpeed(0)
        end
    end)

    Trove:Connect(playBackward.MouseButton1Click, function(...): ...any
        print(activeTrack)
        if activeTrack then
            activeTrack:AdjustSpeed(-1)
        end
    end)
end
