--!strict
--!native
--!optimize 2
-- The plugin itself. KineticForgeMain starts it, and starts it again from fresh copies of
-- the modules whenever their code changes, so everything it makes must go in the Trove it's
-- given. KineticForgeMain cleans that Trove up, even when starting fails partway through.
const AnimationClipProvider = game:GetService("AnimationClipProvider")
const AssetService = game:GetService("AssetService")
const HttpService = game:GetService("HttpService")
const MarketplaceService = game:GetService("MarketplaceService")
const RunService = game:GetService("RunService")
const Selection = game:GetService("Selection")
const StudioService = game:GetService("StudioService")

const FitScroll = require("./FitScroll")
const KeyframeData = require("./KeyframeData")
const RBXML_DOCUMENT = require("./Markup")
const SequencePlayer = require("./SequencePlayer")
const Simulation = require("./Simulation")
const Skeleton = require("./Skeleton")
const TroveModule = require("./Trove")
const PluginTypes = require("./Types")
const RBXMLParser = require("./UIParser")
const Types = require("./UIParser/Types")

type Assembly = PluginTypes.Assembly

const HOME_ADDRESS = "http://localhost"

-- How many intervals the density bar splits the animation into
const DENSITY_INTERVALS = 100

-- Time a key may be ahead of the track and still count as reached. TimePosition comes back with
-- less precision than the key times, and a track without repeat is held 1 ms short of its end
const FRAME_TIME_TOLERANCE = 2e-3

const UPLOAD_CHECK_INTERVAL = 5
const UPLOAD_CHECK_DURATION = 180

-- The upload button's text from the markup. Kept here since an icon button's Text property
-- doesn't hold what it shows, so it can't be read back to restore it after uploading
const UPLOAD_TEXT = ":upload-sharp: Upload Animation"
-- The disclaimer box's usual text, as written in the markup. Kept here rather than read back
-- from the element, since an icon-textlabel's own Text is emptied once its icons are laid out
const OVERWRITE_DISCLAIMER =":triangle-alert-sharp: <b>An animation already exists under this name and will be overwritten.</b>"
-- Shown when uploading fails because the asset creation APIs are still a beta Studio feature
const BETA_DISCLAIMER = ":triangle-alert-sharp: <b>Uploading needs a Studio beta feature. Enable \"CreateAssetAsync Luau API\" in File > Beta Features, then restart Studio.</b>"

const LOADING_SEQUENCE = {
    {
        icon = "hourglass-sharp-fill",
        duration = 0.5
    },
    {
        icon = "hourglass-start-sharp-fill",
        duration = 0.25
    },
    {
        icon = "hourglass-half-sharp-fill",
        duration = 0.25
    },
    {
        icon = "hourglass-end-sharp-fill",
        duration = 0.25
    }
}

-- The keyframe density bar's colours, like a spectrogram's (close to matplotlib's "inferno"):
-- black and purple for little activity, through red and orange, to pale yellow for the most.
-- Each stop is { position from 0 to 1, colour }
const KEYFRAME_ACTIVITY_SPECTRUM: { { any } } = {
    { 0.00, Color3.fromRGB(0, 0, 4) },
    { 0.15, Color3.fromRGB(40, 11, 84) },
    { 0.35, Color3.fromRGB(120, 28, 109) },
    { 0.55, Color3.fromRGB(196, 58, 72) },
    { 0.75, Color3.fromRGB(244, 129, 23) },
    { 0.90, Color3.fromRGB(250, 201, 50) },
    { 1.00, Color3.fromRGB(252, 255, 164) },
}

print("PLUGIN LOADED")

-- The spectrum's colour at alpha (0 to 1), blended between the stops either side of it
const function SpectrumColor(alpha: number): Color3
    alpha = math.clamp(alpha, 0, 1)

    for i = 2, #KEYFRAME_ACTIVITY_SPECTRUM do
        const upper = KEYFRAME_ACTIVITY_SPECTRUM[i]

        if alpha <= upper[1] then
            const lower = KEYFRAME_ACTIVITY_SPECTRUM[i - 1]
            const t = (alpha - lower[1]) / (upper[1] - lower[1])

            return (lower[2] :: Color3):Lerp(upper[2], t)
        end
    end

    return KEYFRAME_ACTIVITY_SPECTRUM[#KEYFRAME_ACTIVITY_SPECTRUM][2]
end

const function CFrameDifference(a: CFrame, b: CFrame): number
    -- Rotation: the angle of the rotation that turns a into b, from 0 to π radians
    local _, angle = (a.Rotation:Inverse() * b.Rotation):ToAxisAngle()
    local rotationDiff = math.abs(angle) / math.pi

    -- Position: distance in studs, scaled so maxDistance or more counts as fully different
    local distance = (a.Position - b.Position).Magnitude
    local positionDiff = math.min(distance, 1)

    return math.max(rotationDiff, positionDiff)
end

-- Returns how much changes on each keyframe (0-1) and the keyframes' times, both in time order.
-- When the poses the sequence was built from are given, they're used instead of reading the
-- sequence's instances back, which takes seconds on long animations
const function ExtractKeyframeWork(sequence: KeyframeSequence | CurveAnimation, poses: KeyframeData.KeyframePoses?): ({ number }, { number })
    -- Each part's CFrame at every time it has a key, from either kind of animation
    const keyframes: { [number]: { [string]: CFrame } } = {}

    -- Key times are floats, so the same frame can differ in its last digits between parts
    const function RoundTime(time: number): number
        return math.floor(time * 1e10) / 1e10
    end

    const function SetKeyframe(time: number, name: string, cframe: CFrame)
        const rounded = RoundTime(time)

        if not keyframes[rounded] then
            keyframes[rounded] = {}
        end

        keyframes[rounded][name] = cframe
    end

    -- Every time one of the curve's axes has a key
    const function AddKeyTimes(curve: Instance, times: { [number]: boolean })
        if curve:IsA("RotationCurve") then
            for _, key in curve:GetKeys() do
                times[key.Time] = true
            end
            return
        end

        -- Vector3Curve and EulerRotationCurve hold a FloatCurve per axis
        for _, axis in curve:GetChildren() do
            if axis:IsA("FloatCurve") then
                for _, key in axis:GetKeys() do
                    times[key.Time] = true
                end
            end
        end
    end

    -- A CurveAnimation mirrors the Pose tree with Folders: each part's Folder holds a Position
    -- curve and a Rotation curve, plus the Folders of the parts under it
    const function SearchCurves(clip: CurveAnimation)
        for _, folder in clip:GetDescendants() do
            if not folder:IsA("Folder") then
                continue
            end

            const position = folder:FindFirstChild("Position")
            const rotation = folder:FindFirstChild("Rotation")
            const positionCurve = if position and position:IsA("Vector3Curve") then position else nil
            const rotationCurve = if rotation and (rotation:IsA("EulerRotationCurve") or rotation:IsA("RotationCurve"))
                then rotation
                else nil

            if not positionCurve and not rotationCurve then
                continue
            end

            const times: { [number]: boolean } = {}

            if positionCurve then
                AddKeyTimes(positionCurve, times)
            end

            if rotationCurve then
                AddKeyTimes(rotationCurve, times)
            end

            for time in times do
                local cframe = CFrame.identity

                if rotationCurve then
                    const rotated = if rotationCurve:IsA("EulerRotationCurve")
                        then rotationCurve:GetRotationAtTime(time)
                        else (rotationCurve :: RotationCurve):GetValueAtTime(time)

                    cframe = rotated or CFrame.identity
                end

                if positionCurve then
                    const value = positionCurve:GetValueAtTime(time)
                    cframe = CFrame.new(value[1] or 0, value[2] or 0, value[3] or 0) * cframe.Rotation
                end

                SetKeyframe(time, folder.Name, cframe)
            end
        end
    end

    const function SearchKeyframesOfKeyframes(x: Keyframe | Pose, timePosition: number)
        if x:IsA("Keyframe") then
            for _, pose in x:GetPoses() do
                SearchKeyframesOfKeyframes(pose :: Keyframe | Pose, timePosition)
            end
        elseif x:IsA("Pose") then
            const subPoses = x:GetSubPoses()

            if #subPoses > 0 then
                for _, pose in subPoses do

                    SearchKeyframesOfKeyframes(pose :: Keyframe | Pose, timePosition)
                end
            end

            SetKeyframe(timePosition, x.Name, x.CFrame)
        end
    end

    -- local sizeEstimate = -1

    if poses then
        for time, timePoses in poses do
            for name, cframe in timePoses do
                SetKeyframe(time, name, cframe)
            end
        end
    elseif sequence:IsA("KeyframeSequence") then
        for _, keyframe in sequence:GetChildren() do
            if keyframe:IsA("Keyframe") then
                SearchKeyframesOfKeyframes(keyframe, keyframe.Time)
            end
        end
    elseif sequence:IsA("CurveAnimation") then
        SearchCurves(sequence)
    end

    -- In time order: GetChildren doesn't promise keyframes in order, and curves have no order
    const times: { number } = {}

    for time in keyframes do
        table.insert(times, time)
    end

    table.sort(times)

    const prevCFrames: { [string]: { cf: CFrame, frame: number } } = {}
    const work: { number } = {}

    for i, time in times do
        work[i] = 0

        for name, cf in keyframes[time] do
            const previous = prevCFrames[name]

            if not previous then
                prevCFrames[name] = { cf = cf, frame = i }
            elseif i - previous.frame <= 10 then
                const diff = CFrameDifference(previous.cf, cf)
                work[i] += diff
                prevCFrames[name] = { cf = cf, frame = i }
            end
        end
    end

    -- Scaled to 0-1. A loop rather than math.max(table.unpack(work)), which errors on long
    -- animations (too many arguments)
    local max = 0

    for _, value in work do
        max = math.max(max, value)
    end

    if max > 0 then
        for i, value in work do
            work[i] = value / max
        end
    end

    return work, times
end

return function(_plugin: Plugin, widget: DockWidgetPluginGui, button: PluginToolbarButton, Trove: TroveModule.Trove)
    const connectedSignal = Trove:Add(Instance.new("BindableEvent"))
    const disconnectedSignal = Trove:Add(Instance.new("BindableEvent"))
    const previewLoadedSignal = Trove:Add(Instance.new("BindableEvent"))
    const previewUnloadedSignal = Trove:Add(Instance.new("BindableEvent"))

    const trovePoll = Trove:Extend()
    -- Replaced on every start of the simulation window (see StartSimulation)
    local troveSimulation = Trove:Extend()
    const troveScrubberTracker = Trove:Extend()
    -- The keyframe density bars, replaced whenever another animation is previewed
    const troveDensity = Trove:Extend()
    -- The checks for a newly uploaded animation (see RefreshUntilUploaded)
    const troveUploadRefresh = Trove:Extend()
    const troveAnimation = Trove:Extend()

    local connected = false
    local port = 8080

    local keyframeData: { any }? = nil
    -- Names of the objects in the last synced animation, which a rig needs a joint for each of.
    -- nil until keyframes have been synced.
    local syncedObjects: { string }? = nil
    local animationData: KeyframeData.Animation? = nil

    -- The preview that's playing, so starting another one can stop it first
    local activePreview: TroveModule.Trove? = nil
    -- The clip and rig last previewed, which Reset Pose puts back on the first frame
    local previewSequence: AnimationClip? = nil
    local previewAssembly: Assembly? = nil
    local activeTrack: AnimationTrack? = nil
    local keyframeCount = 0
    -- The previewed animation's key times in seconds, in order. Frame n in the frame box is
    -- keyframeTimes[n]
    local keyframeTimes: { number } = {}
    local currentFrame = 1
    -- Whether previews start over at their end (the repeat button), or stop there
    local looping = true
    -- While the scrubber is being dragged, so the playing track doesn't move it back
    local scrubbing = false
    -- What the code itself last wrote to the frame box, so that isn't taken as the user typing.
    -- A flag set around the write wouldn't work: Text changes are handled later (deferred events)
    local writtenFrameText = ""

    local cachedAnimations: { [string]: { animationId: number, animationName: string, node: Types.Node? } } = {}
    -- Each asset's name by id, so an animation's info is only fetched once
    const productNames: { [number]: string } = {}
    -- The ids the list was last built from
    const listedIds: { [number]: boolean } = {}
    local updatingList = false
    local uploadCheck = 0
    -- While Upload has swapped the selection to the clip, so that doesn't count as the previewed rig
    -- being deselected (see OnSelectionChanged)
    local uploadSelecting = false
    -- Whether the box is showing BETA_DISCLAIMER rather than OVERWRITE_DISCLAIMER
    local showingBetaDisclaimer = false

    const function BuildUI(documentSource: Types.DocumentSource): (Types.Document, RBXMLParser.Page)
        -- Build main UI
        local linkedStyles: StyleSheet? = nil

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

            linkedStyles = styles
        end

        const document = RBXMLParser.ParseDocument(documentSource)
        -- The parser adds per-element rules (width, height) to the sheet the page actually uses
        document.StyleSheet = linkedStyles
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

    const generateSkeleton = GetElement("generate-skeleton-button") :: TextButton

    const connectionStatus = GetElement("status") :: TextLabel
    const connectButton = GetElement("connect") :: TextButton
    const portLabel = GetElement("port") :: TextBox
    const connectedContent = GetElement("connected-content") :: Frame
    const syncKeyframesButton = GetElement("sync-keyframes") :: TextButton
    const nodeWindow = GetElement("node-window") :: Frame
    const assemblyName = GetElement("assembly-name")  :: TextLabel
    const assemblyLabel = GetElement("assembly-label")  :: TextLabel
    const simulationBounds = GetElement("sim-bounds")  :: Frame
    const animationInterface = GetElement("animation-interface") :: Frame
    const warningLabelNode = PAGE.GetObjectById("keyframe-warnings") :: Types.Node
    const warningLabelContainer = GetElement("keyframe-warnings") :: Frame
    const applyKeyframesButton = GetElement("apply-keyframes") :: TextButton

    const animationSelectorNodes = PAGE.GetObjectById("animation-selectors") :: Types.Node

    const previewStatus = GetElement("preview-status") :: TextLabel
    const loopButton = GetElement("anim-loop") :: TextButton
    const stopButton = GetElement("anim-stop") :: TextButton
    const stepBackward = GetElement("anim-step-backwards") :: TextButton
    const playBackward = GetElement("anim-play-backwards") :: TextButton
    const pause = GetElement("anim-start-pause") :: TextButton
    const playForward = GetElement("anim-play-forwards") :: TextButton
    const stepForward = GetElement("anim-step-forwards") :: TextButton
    const frameBox = GetElement("frame-box") :: TextBox
    const frameTotal = GetElement("frame-total") :: TextLabel
    const keyframeDensity = GetElement("keyframe-density") :: Frame
    const scrubberContainer = GetElement("scrubber-container") :: Frame
    const scrubber = GetElement("scrubber") :: TextButton
    const scrubberButton = GetElement("scrubber-button") :: TextButton
    const scrubberTracker = GetElement("scrubber-tracker") :: Frame

    const animationNameBox = GetElement("anim-name-box") :: TextBox
    const uploadButton = GetElement("upload-button") :: TextButton
    const disclaimerText = GetElement("overwrite-disclaimer") :: TextLabel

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

    -- Whether the previewed rig is still selected, either itself or anything inside it
    const function IsPreviewAssemblySelected(): boolean
        const assembly = previewAssembly

        if not assembly then
            return false
        end

        for _, object in Selection:Get() do
            if object == assembly or object:IsDescendantOf(assembly) then
                return true
            end
        end

        return false
    end

    -- Whether the player has a rig to work on: a valid rig selected, or anything inside the rig
    -- that's previewing (e.g. one of its parts), so the controls stay usable while picking parts
    const function HasPlayerRig(): boolean
        return (GetSelectedRig()) ~= nil or IsPreviewAssemblySelected()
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

    -- Uploading needs a name, so the upload button stays disabled while the name box is empty.
    -- Checked whenever the name changes and whenever an animation is loaded, since loading one
    -- into an empty box doesn't change the text
    const function UpdateNameCondition()
        SetButtonEnabled("upload-button", "no_name", #animationNameBox.Text > 0)
    end

    const function UpdateApplyButton()
        -- Nothing to apply until keyframes are synced, so the section stays hidden until then,
        -- however often the selection changes
        if keyframeData == nil then
            animationInterface:AddTag("hidden")
            return
        end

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

    -- The scrubber's centre can't go closer to either end than half its width, so the track's
    -- start and end sit that far in. This is that half width, as a fraction of the container
    const function ScrubberInset(): number
        const containerWidth = scrubberContainer.AbsoluteSize.X

        return if containerWidth > 0 then scrubber.AbsoluteSize.X / containerWidth / 2 else 0
    end

    -- Moves the scrubber to a point in the animation, from 0 (start) to 1 (end)
    const function SetScrubberAlpha(alpha: number)
        const inset = ScrubberInset()
        scrubber.Position = UDim2.fromScale(math.map(math.clamp(alpha, 0, 1), 0, 1, inset, 1 - inset), 0)
    end

    -- Where the scrubber is in the animation, from 0 (start) to 1 (end)
    const function GetScrubberAlpha(): number
        const inset = ScrubberInset()

        if inset >= 0.5 then
            return 0
        end

        return math.clamp(math.map(scrubber.Position.X.Scale, inset, 1 - inset, 0, 1), 0, 1)
    end

    const function ClampScrubber()
        if scrubberContainer.AbsoluteSize.X == 0 then
            const event = Instance.new("BindableEvent")

            troveScrubberTracker:Add(event)
            troveScrubberTracker:Connect(scrubberContainer:GetPropertyChangedSignal("AbsoluteSize"), function(...)
                if scrubberContainer.AbsoluteSize.X > 0 then
                    event:Fire()
                end
            end)

            event.Event:Wait()

            troveScrubberTracker:Clean()
        end

        -- Position.X.Scale is already a fraction of the container, so it only needs keeping inside
        -- the inset, which changes with the container's width
        const inset = ScrubberInset()
        const scale = scrubber.Position.X.Scale

        if scale < inset or scale > 1 - inset then
            scrubber.Position = UDim2.fromScale(math.clamp(scale, inset, 1 - inset), 0)
        end
    end

    -- The last keyframe at or before the time, by binary search
    const function FrameAtTime(time: number): number
        local low, high = 1, #keyframeTimes

        if high == 0 or time + FRAME_TIME_TOLERANCE <= keyframeTimes[1] then
            return 1
        end

        while low < high do
            const middle = (low + high + 1) // 2

            if keyframeTimes[middle] <= time + FRAME_TIME_TOLERANCE then
                low = middle
            else
                high = middle - 1
            end
        end

        return low
    end

    -- Shows the frame number without it counting as the user typing one in
    const function SetFrameText(frame: number)
        currentFrame = frame

        const text = tostring(frame)

        if frameBox.Text ~= text then
            writtenFrameText = text
            frameBox.Text = string.format(`%0{#frameTotal.Text}d`, frame)
        end
    end

    -- Fills keyframe-density with DENSITY_INTERVALS bars, one per equal slice of the animation's
    -- length. Each is coloured along KEYFRAME_ACTIVITY_SPECTRUM by the average work of the keyframes
    -- inside its slice; a slice with no keyframes gets the darkest colour. The container spans the same width the
    -- scrubber's centre moves across, so each bar sits under the part of the animation it shows
    const function DrawKeyframeDensity(work: { number }, times: { number })
        troveDensity:Clean()

        const count = #times

        if count == 0 then
            return
        end

        const sums = table.create(DENSITY_INTERVALS, 0)
        const counts = table.create(DENSITY_INTERVALS, 0)
        -- From 0 rather than the first key, like the track and so the scrubber
        const length = times[count]

        for i, time in times do
            const alpha = if length > 0 then time / length else 0
            -- The last key, at exactly the end, belongs in the last slice rather than one past it
            const interval = math.clamp(math.floor(alpha * DENSITY_INTERVALS) + 1, 1, DENSITY_INTERVALS)

            sums[interval] += work[i] or 0
            counts[interval] += 1
        end

        -- Each slice's average, scaled so the busiest slice is white. Otherwise averaging keeps
        -- every slice below the single busiest keyframe and the whole bar comes out dark
        const averages = table.create(DENSITY_INTERVALS, 0)
        local maxAverage = 0

        for interval = 1, DENSITY_INTERVALS do
            if counts[interval] > 0 then
                averages[interval] = sums[interval] / counts[interval]
                maxAverage = math.max(maxAverage, averages[interval])
            end
        end

        for interval = 1, DENSITY_INTERVALS do
            const average = averages[interval]

            const bar = troveDensity:Add(Instance.new("Frame"))
            bar.Name = `Interval{interval}`
            bar.BorderSizePixel = 0
            bar.BackgroundColor3 = SpectrumColor(average ^ 0.5)
            bar.Size = UDim2.fromScale(1 / DENSITY_INTERVALS, 1)
            bar.Position = UDim2.fromScale((interval - 1) / DENSITY_INTERVALS, 0)
            -- In case the container's styles give it a list layout
            bar.LayoutOrder = interval
            bar.Parent = keyframeDensity
        end
    end

    -- Takes the key times from a newly previewed animation, starts the frame count over and
    -- redraws the density bar. Pass the poses the sequence was built from, if there are any, to skip
    -- reading them back from the sequence
    const function LoadFrameTimes(sequence: KeyframeSequence | CurveAnimation, poses: KeyframeData.KeyframePoses?)
        local work, times = ExtractKeyframeWork(sequence, poses)

        -- Every frame of the bake, not just the times something is keyed: a frame where no part
        -- has a key (all moving in straight lines, or settled) is still a frame, and the clip's
        -- keys are on Studio's playback steps rather than Blender's frames anyway. So frame n in
        -- the box is the bake's nth frame. Clips without the frame record fall back to key times
        const fps, frameCount = KeyframeData.GetFrames(sequence)
        if fps and frameCount then
            const frameTimes: { number } = table.create(frameCount)
            const frameWork: { number } = table.create(frameCount, 0)

            for frame = 1, frameCount do
                frameTimes[frame] = (frame - 1) / fps
            end

            -- Each key's change goes to the frame nearest it
            for i, time in times do
                const frame = math.clamp(math.round(time * fps) + 1, 1, frameCount)
                frameWork[frame] = math.max(frameWork[frame], work[i])
            end

            times, work = frameTimes, frameWork
        end

        keyframeTimes = times
        keyframeCount = #times
        frameTotal.Text = tostring(keyframeCount)
        SetFrameText(1)
        DrawKeyframeDensity(work, times)
    end

    -- Sets whether previews repeat, updating the repeat button's icon and the track that's playing
    const function SetLooping(value: boolean)
        looping = value
        loopButton.Text = if value then ":repeat-sharp:" else ":repeat-off-sharp-fill:"

        if activeTrack then
            SequencePlayer.SetLooped(activeTrack, value)
        end
    end

    -- Shows the pause button as paused and stops the track where it is
    const function ShowPaused()
        pause:AddTag("paused")
        pause.Text = ":play-sharp:"
    end

    -- With repeat off, a track that has stopped at the end it's heading for starts over from the
    -- other end when it's played that way again
    const function RestartIfFinished(track: AnimationTrack, direction: number)
        if not looping and SequencePlayer.IsAtEnd(track, direction) then
            track.TimePosition = if direction > 0 then 0 else track.Length
        end
    end

    const function PlayAnimation()
        pause:RemoveTag("paused")
        pause.Text = ":pause-sharp:"
        if activeTrack then
            RestartIfFinished(activeTrack, 1)
            activeTrack:AdjustSpeed(1)
        end
    end

    const function PauseAnimation()
        if not pause:HasTag("paused") then
            pause:AddTag("paused")
            pause.Text = ":play-sharp:"
        else
            pause:RemoveTag("paused")
            pause.Text = ":pause-sharp:"
        end

        if activeTrack then
            if not pause:HasTag("paused") then
                RestartIfFinished(activeTrack, 1)
            end

            activeTrack:AdjustSpeed(pause:HasTag("paused") and 0 or 1)
        end
    end

    const function RewindAnimation()
        pause:RemoveTag("paused")
        pause.Text = ":pause-sharp:"

        if activeTrack then
            RestartIfFinished(activeTrack, -1)
            activeTrack:AdjustSpeed(-1)
        end
    end

    -- Pauses the preview on a keyframe, moving the scrubber and frame number to match
    const function GoToFrame(frame: number)
        const track, assembly = activeTrack, previewAssembly

        if not track or not assembly or #keyframeTimes == 0 then
            return
        end

        frame = math.clamp(frame, 1, #keyframeTimes)

        ShowPaused()
        SequencePlayer.ShowTime(track, assembly, keyframeTimes[frame])
        SetFrameText(frame)

        if track.Length > 0 then
            SetScrubberAlpha(keyframeTimes[frame] / track.Length)
        end
    end

    -- Pauses the preview wherever the scrubber is, while it's dragged
    const function SeekToScrubber()
        const track, assembly = activeTrack, previewAssembly

        if not track or not assembly or track.Length == 0 then
            return
        end

        const time = GetScrubberAlpha() * track.Length

        ShowPaused()
        SequencePlayer.ShowTime(track, assembly, time)
        SetFrameText(FrameAtTime(time))
    end

    -- Drags the scrubber, holding the preview at wherever it's moved to. grabbed is true when the
    -- scrubber itself was pressed, so it keeps its distance from the cursor rather than jumping.
    -- Pressing the track around it jumps the scrubber to the cursor first
    const function MoveScrubber(x: number, grabbed: boolean)
        const containerX = scrubberContainer.AbsolutePosition.X
        const containerWidth = scrubberContainer.AbsoluteSize.X

        if containerWidth == 0 then
            return
        end

        const anchorX = scrubber.AbsolutePosition.X + scrubber.AbsoluteSize.X * scrubber.AnchorPoint.X
        const cursorOffset = if grabbed then anchorX - x else 0

        const function MoveTo(cursorX: number)
            const inset = ScrubberInset()
            const position = (cursorX + cursorOffset - containerX) / containerWidth

            scrubber.Position = UDim2.fromScale(math.clamp(position, inset, 1 - inset), 0)
            SeekToScrubber()
        end

        -- A drag that never finished (e.g. the mouse was released outside the widget)
        troveScrubberTracker:Clean()
        scrubbing = true

        if not grabbed then
            MoveTo(x)
        end

        troveScrubberTracker:Connect(scrubberTracker.InputChanged, function(input: InputObject): ...any
            if input.UserInputType == Enum.UserInputType.MouseMovement then
                MoveTo(input.Position.X)
            end
        end)

        troveScrubberTracker:Connect(scrubberTracker.InputEnded, function(input: InputObject): ...any
            if input.UserInputType == Enum.UserInputType.MouseButton1 then
                scrubbing = false
                troveScrubberTracker:Clean()
            end
        end)
    end

    -- Moves the scrubber and frame number with the track every frame, until the preview is
    -- cleaned up. TimePosition doesn't fire a changed signal as the track plays, so it's polled.
    -- Skipped while the scrubber is dragged, which sets the time itself
    const function FollowTrack(preview: TroveModule.Trove, track: AnimationTrack)
        preview:Connect(RunService.RenderStepped, function()
            -- Length is 0 until the clip has loaded
            if scrubbing or track.Length == 0 then
                return
            end

            SetScrubberAlpha(track.TimePosition / track.Length)

            -- A track with repeat off stops itself at the end, so show the player as paused
            if track.Speed == 0 and not pause:HasTag("paused") then
                ShowPaused()
            end

            const frame = FrameAtTime(track.TimePosition)

            if frame ~= currentFrame then
                SetFrameText(frame)
            end
        end)
    end

    -- Ends the preview: puts the rig back in its rest pose and clears the player
    const function UnloadPreview()
        if activePreview then
            -- Its cleanup shows the first frame, the rest pose, before stopping the track
            activePreview:Destroy()
        end

        activePreview, activeTrack = nil, nil
        previewSequence, previewAssembly = nil, nil

        keyframeTimes = {}
        keyframeCount = 0
        troveDensity:Clean()
        frameTotal.Text = "0"
        SetFrameText(0)
        SetScrubberAlpha(0)
        ShowPaused()

        SetButtonEnabled("reset-pose-button", "preview", false)
        previewUnloadedSignal:Fire()
    end

    -- Starts the simulation window over. The old run is removed first, and each run gets its own
    -- trove, so a run whose deferred setup hasn't finished yet is cleaned up rather than left
    -- running alongside the new one
    const function StartSimulation(items: { [string]: string })
        Trove:Remove(troveSimulation)
        troveSimulation = Trove:Extend()
        Simulation.InitWindow(troveSimulation, PAGE, _DOCUMENT, items)
    end

    -- Clears the keyframes synced from Blender: the simulation window, the synced and decoded data,
    -- and the Apply Keyframes section. Sync Keyframes has to be clicked again to bring them back.
    -- The animation previewing on the rig isn't touched
    const function ClearSyncedData()
        Trove:Remove(troveSimulation)
        troveSimulation = Trove:Extend()
        keyframeData = nil
        syncedObjects = nil
        animationData = nil
        nodeWindow:AddTag("hidden")
        animationInterface:AddTag("hidden")
        SetButtonEnabled("import-keyframes-button", "animationdata", false)
    end

    -- One row in the animation list: a button that previews the animation, and its id in a box
    -- that can be selected and copied but not edited
    const function CreateAnimationButton(data: { animationId: number, animationName: string }, index: number?): Types.Node
        const row = RBXMLParser.CreateDocumentNode({
            tag = "frame",
            attributes = {
                styles = { "list-horizontal-no-padding", "fill-x", "clear" },
            },
        }, _DOCUMENT)

        const idBox = RBXMLParser.CreateDocumentNode({
            tag = "textbox",
            attributes = {
                styles = { "container", "center", },
                text = tostring(data.animationId),

                texteditable = false,
                cleartextonfocus = false,

                width="125px"
            },
        }, _DOCUMENT)

        const rowNum = RBXMLParser.CreateDocumentNode({
            tag = "textlabel",
            innerText = tostring(index or 0),
            attributes = {
                styles = { "left-justify", "container", "center" },
                width="2% + 20px"
            },
        }, _DOCUMENT)

        const node = RBXMLParser.CreateDocumentNode({
            tag = "icon-textbutton",
            innerText = data.animationName,
            attributes = {
                -- flex: shrinks to whatever the id box leaves
                -- truncate: one line, cut off with "..." when the name is too long
                styles = { "left-justify", "flex", "container", "truncate" },
                width="100%",
                -- The same for the icon row, in case the name ever has icons in it
                nowrap = true,
            },
            eventHandlers = {
                mousebutton1click = function(_node: Types.Node, _document: Types.Document?, ...: any?)
                    const success, sequence = pcall(function()
                        -- AnimationClipProvider:Get
                        return AnimationClipProvider:GetAnimationClipAsync(`rbxassetid://{data.animationId}`)
                    end)

                    if not success then
                        warn(sequence)
                        return
                    end

                    const assembly = GetSelectedRig()

                    if not assembly then
                        warn("Select one rig with a generated skeleton to play the keyframes on.")
                        return
                    end

                    -- Previewing an uploaded animation replaces the imported one, so its data is cleared
                    ClearSyncedData()

                    LoadFrameTimes(sequence)
                    animationNameBox.Text = data.animationName
                    UpdateNameCondition()

                    sequence.Name = data.animationName

                    if activePreview then
                        activePreview:Destroy()
                    end

                    activePreview, activeTrack = SequencePlayer.LoadSequence(sequence, assembly, Trove)
                    -- The repeat button follows the loaded animation's own Loop setting
                    SetLooping(sequence.Loop)

                    previewSequence = sequence

                    previewAssembly = assembly
                    SetButtonEnabled("reset-pose-button", "preview", true)

                    if activeTrack and activePreview then
                        -- print(sequence:GetDescendants())

                        PlayAnimation()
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
            PAGE.InsertEnd(animationSelectorNodes, row)
            PAGE.InsertEnd(row, rowNum)
            PAGE.InsertEnd(row, node)
            PAGE.InsertEnd(row, idBox)
        end)

        return node
    end

    -- Fetches the user's animations and rebuilds the list, but only when the set of animations has
    -- changed. Returns whether an animation that wasn't listed before showed up
    const function UpdateAnimationsList(): boolean
        const userId = StudioService:GetUserId()

        -- One at a time, since each call yields while it fetches and both would rebuild the list
        if userId == 0 or updatingList then
            return false
        end

        updatingList = true

        const success, ids = pcall(function()
            const pages = AnimationClipProvider:GetAnimationsAsync(userId)
            const found: { number } = {}

            while true do
                for _, assetId in pages:GetCurrentPage() do
                    table.insert(found, assetId)
                end

                if pages.IsFinished then
                    break
                end

                pages:AdvanceToNextPageAsync()
            end

            return found
        end)

        if not success then
            updatingList = false
            warn(ids)
            return false
        end

        -- Listed in the reverse of the order they're fetched in
        for i = 1, #ids // 2 do
            ids[i], ids[#ids - i + 1] = ids[#ids - i + 1], ids[i]
        end

        local added = false
        local listedCount = 0

        for _ in listedIds do
            listedCount += 1
        end

        for _, assetId in ids do
            if not listedIds[assetId] then
                added = true
            end
        end

        -- Nothing added or removed, so the buttons already match
        if not added and #ids == listedCount then
            updatingList = false
            return false
        end

        table.clear(cachedAnimations)
        table.clear(listedIds)

        if animationSelectorNodes.element then
            animationSelectorNodes.element:ClearAllChildren()
        end

        for index, assetId in ids do
            local name = productNames[assetId]

            if not name then
                const ok, info = pcall(MarketplaceService.GetProductInfoAsync, MarketplaceService, assetId, Enum.InfoType.Asset)

                if ok then
                    name = info.Name
                    productNames[assetId] = name
                else
                    name = tostring(assetId)
                end
            end

            const data = {
                animationId = assetId,
                animationName = name,
            }

            listedIds[assetId] = true
            cachedAnimations[name] = data

            const node = CreateAnimationButton(data, index)

            data.node = node
        end

        updatingList = false

        return added
    end

    -- After an upload, checks the list every few seconds until the new animation shows up. Studio
    -- doesn't say when its upload dialog is done, so this gives the user a few minutes to finish
    -- it. An upload that overwrites an existing animation keeps its id, so the list wouldn't change
    -- for it anyway; that just runs until the time is up
    const function RefreshUntilUploaded()
        -- A second upload starts the wait over rather than checking twice as often. The older
        -- check stops itself at its next wake-up instead of being cancelled, since cancelling it
        -- partway through UpdateAnimationsList would leave the list marked as still updating
        uploadCheck += 1
        const check = uploadCheck

        -- Still in the trove, so unloading the plugin stops it
        troveUploadRefresh:Add(task.spawn(function()
            const deadline = os.clock() + UPLOAD_CHECK_DURATION

            -- Checks straight away first, since the new animation is often listed already
            while os.clock() < deadline and check == uploadCheck do
                if UpdateAnimationsList() then
                    break
                end

                task.wait(UPLOAD_CHECK_INTERVAL)
            end
        end))
    end

    const function OnSelectionChanged()
        -- Deselecting the rig ends its preview, so the animation stops posing it. Upload's own
        -- brief swap of the selection to the clip doesn't count
        if previewAssembly and not uploadSelecting and not IsPreviewAssemblySelected() then
            UnloadPreview()
        end

        const selected = GetSelectedAssemblies()

        -- Generating rigs every selected assembly, but importing only applies to one
        SetButtonEnabled("generate-skeleton-button", "selected", #selected > 0)
        SetButtonEnabled("import-keyframes-button", "selected", #selected == 1)
        SetButtonEnabled("import-keyframes-button", "animationdata", animationData ~= nil)
        SetButtonEnabled("reset-pose-button", "preview", previewSequence ~= nil)
        -- The player needs one valid rig selected (or something inside the previewing rig), as well
        -- as an animation previewing on it
        SetButtonEnabled("upload-section", "rig", HasPlayerRig())
        SetButtonEnabled("upload-section", "preview", activeTrack ~= nil and previewSequence ~= nil)

        const detected = PAGE.GetObjectById("detected-assemblies")
        const detectedElement = detected and detected.element

        if detectedElement and detectedElement:IsA("TextLabel") then
            detectedElement.Text = `Detected assemblies: {#selected}`
        end

        -- Recheck the rig whenever the selection changes, not just when keyframes are synced
        task.defer(UpdateApplyButton)
    end

    const function OnWidgetToggled()
        widget.Enabled = not widget.Enabled
    end

    Trove:Connect(button.Click, OnWidgetToggled)
    Trove:Connect(Selection.SelectionChanged, OnSelectionChanged)

    Trove:Connect(generateSkeleton.MouseButton1Click, function(...): ...any
        const assemblies = GetSelectedAssemblies()

        for _, assembly in assemblies do
            Skeleton.Generate(assembly)
        end

        -- Generating can turn the selection into a valid rig, so everything that depends on the
        -- selected rig is checked again, as if the selection had changed (this also rechecks Apply)
        task.defer(OnSelectionChanged)
    end)

    Trove:Connect(connectButton.MouseButton1Click, function()
        -- The polling threads are owned by trovePoll, so cleaning it stops them straight away, even
        -- mid-request. That's also what stops them when the plugin unloads
        if connected then
            trovePoll:Clean()
            connected = false
            disconnectedSignal:Fire()
            return
        end

        -- A click while still connecting starts over instead of polling twice
        trovePoll:Clean()

        connectButton:AddTag("disabled")

        port = tonumber(portLabel.Text) or 8080

        trovePoll:Add(task.spawn(function()
            const animation = trovePoll:Add(task.spawn(function()
                local index = 1

                while true do
                    connectionStatus.Text = `:{LOADING_SEQUENCE[index + 1].icon}:Connecting...`

                    task.wait(LOADING_SEQUENCE[index + 1].duration)

                    index = (index + 1) % #LOADING_SEQUENCE
                end
            end))

            while true do
                const success, err = pcall(HttpService.RequestAsync, HttpService, {
                    Url = `{HOME_ADDRESS}:{port}`,
                    Method = "GET"
                })

                pcall(task.cancel, animation)

                if not success then
                    -- Says why, since a blocked request and a closed Blender look the same otherwise
                    const reason = tostring(err)
                    const lower = string.lower(reason)
                    if string.find(lower, "not enabled") or string.find(lower, "permission") or string.find(lower, "denied") then
                        warn(`Kinetic Forge isn't allowed to make HTTP requests ({reason}). Turn on File > Experience Settings > Security > Allow HTTP Requests and click Save, and allow Kinetic Forge's HTTP access to localhost in Plugins > Manage Plugins, then connect again.`)
                    elseif not connected then
                        warn(`Couldn't reach Blender at {HOME_ADDRESS}:{port} ({reason}). Check that Blender is open with the add-on enabled, and that its Export box shows the same port.`)
                    end

                    connectionStatus.Text = ":x-sharp: Failed to Establish Connection"
                    task.wait(2)

                    break
                elseif success then
                    if not connected then
                        connected = true
                        connectedSignal:Fire()
                    else
                        -- Only checks the Blender server is still there. The animation list is
                        -- refreshed on startup and after uploads instead (see RefreshUntilUploaded)
                        task.wait(1)
                    end
                end
            end

            -- Only reached when a request fails. A disconnect click cancels this thread instead
            connected = false
            disconnectedSignal:Fire()
        end))
    end)

    Trove:Connect(connectedSignal.Event, function()
        connectButton:RemoveTag("disabled")
        connectButton.Text = "Disconnect"
        connectionStatus.Text = ":server-open-sharp: Connected"
        connectedContent:RemoveTag("hidden")
        animationInterface:AddTag("hidden")

        -- Nothing synced is shown until Sync Keyframes is clicked again (a disconnect clears it)
        nodeWindow:AddTag("hidden")
    end)

    Trove:Connect(disconnectedSignal.Event, function()
        connectButton:RemoveTag("disabled")
        connectButton.Text = "Connect To Server"
        connectionStatus.Text = ":server-closed-sharp: Not Connected"
        connectedContent:AddTag("hidden")

        -- So after reconnecting the keyframes have to be synced again before anything is shown
        ClearSyncedData()
    end)

    Trove:Connect(syncKeyframesButton.MouseButton1Click, function()
        if not connected then
            return
        end

        syncKeyframesButton.Text = "Syncing Keyframes..."

        const success, response = pcall(HttpService.RequestAsync, HttpService, {
            Url = `{HOME_ADDRESS}:{port}/keyframes`,
            Method = "GET"
        })

        -- A failed export comes back as an error status with a plain-text body, which isn't JSON.
        -- Say what Blender sent instead of letting JSONDecode fail on it
        if success and not response.Success then
            warn(`Blender couldn't export the keyframes ({response.StatusCode} {response.StatusMessage}): {response.Body:sub(1, 200)}. Check Blender's console for the error.`)
            syncKeyframesButton.Text = "Failed to Sync."
            task.delay(2, function()
                syncKeyframesButton.Text = "Sync Keyframes"
            end)
            return
        end

        if success then
            const body = HttpService:JSONDecode(response.Body)
            keyframeData = body
            syncedObjects = body.objects

            assemblyName.Text = body.collection
            assemblyLabel.Text = `{body.count} keyframed elements`

            nodeWindow:RemoveTag("hidden")

            const objs: { [string]: string } = {}

            print(body.objects)

            for i = 1, 100 do
                objs[tostring(i)] = body.objects[tostring(i)]
            end

            StartSimulation(objs)

            task.defer(UpdateApplyButton)

            syncKeyframesButton.Text = "Successfully Synced!"
        else
            -- response holds the request's error here
            warn(`Couldn't get the keyframes from Blender ({tostring(response)}). Check that Blender is still open, and that HTTP requests are allowed (File > Experience Settings > Security > Allow HTTP Requests).`)
            syncKeyframesButton.Text = "Failed to Sync."
        end

        task.delay(2, function()
            syncKeyframesButton.Text = "Sync Keyframes"
        end)
    end)

    Trove:Connect(applyKeyframesButton.MouseButton1Click, function(...): ...any
        if applyKeyframesButton:HasTag("disabled") then
            return
        end

        applyKeyframesButton:AddTag("disabled")

        -- The whole apply. Run below so the button is enabled again however it ends: done, nothing
        -- decoded, no rig selected, or an error part way (like a rig without a skeleton)
        const function Apply()
            -- Diagnostic: how long each step of applying takes, printed once the preview is playing
            const started = os.clock()
            local mark = started
            const timings: { string } = {}
            const function Lap(label: string)
                const now = os.clock()
                table.insert(timings, `{label} {string.format("%.3f", now - mark)}s`)
                mark = now
            end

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

            Lap("decode")

            const assembly = GetSelectedRig()
            if not assembly then
                warn("Select one rig with a generated skeleton to play the keyframes on.")
                return
            end

            const sequence, poses = KeyframeData.ApplyAnimationDataToAssembly(data, assembly)
            Lap("build clip")
            KeyframeData.CheckRig(data, assembly)
            Lap("check rig")
            LoadFrameTimes(sequence, poses)
            Lap("frame times")

            -- Otherwise every click adds another stepping loop on top of the last. Cleaning it up also
            -- puts the rig it was playing on back in its rest pose, even when that's a different rig.
            if activePreview then
                activePreview:Destroy()
            end

            activePreview, activeTrack = SequencePlayer.LoadSequence(sequence, assembly, Trove)
            Lap("load track")
            -- The repeat button follows the loaded animation's own Loop setting
            SetLooping(sequence.Loop)
            previewSequence = sequence
            UpdateNameCondition()

            previewLoadedSignal:Fire()

            const build = KeyframeData.LastBuildTimings
            print(`Applied keyframes in {string.format("%.3f", os.clock() - started)}s: {table.concat(timings, ", ")}`
                .. (if build then ` (build clip: {build})` else ""))

            previewAssembly = assembly
            SetButtonEnabled("reset-pose-button", "preview", true)

            if activeTrack and activePreview then
                PlayAnimation()
                FollowTrack(activePreview, activeTrack)
            end
        end

        task.spawn(function()
            xpcall(Apply, function(err)
                warn(`Applying keyframes failed: {debug.traceback(tostring(err))}`)
            end)

            applyKeyframesButton:RemoveTag("disabled")
        end)
    end)

    Trove:Connect(previewLoadedSignal.Event, function()
        if not previewSequence then
            return
        end

        -- Uploading also needs a valid rig selected (see OnSelectionChanged). Checked again here,
        -- since the selected model can become a valid rig without the selection changing, e.g. by
        -- generating its skeleton after selecting it
        SetButtonEnabled("upload-section", "rig", HasPlayerRig())
        SetButtonEnabled("upload-section", "preview", true)

        previewStatus.Text =`Previewing: {previewSequence.Name}`
    end)

    Trove:Connect(previewUnloadedSignal.Event, function()
        previewStatus.Text = "Preview an animation to upload"
        SetButtonEnabled("upload-section", "preview", false)
    end)

    Trove:Connect(playForward.MouseButton1Click, function(...): ...any
        PlayAnimation()
    end)

    Trove:Connect(pause.MouseButton1Click, function(...): ...any
        PauseAnimation()
    end)

    Trove:Connect(playBackward.MouseButton1Click, function(...): ...any
        RewindAnimation()
    end)

    -- While playing: back to the start, paused. While stopped: unload the preview
    Trove:Connect(stopButton.MouseButton1Click, function(...): ...any
        const track, assembly = activeTrack, previewAssembly

        if not track or not assembly then
            return
        end

        if track.Speed ~= 0 then
            ShowPaused()
            SequencePlayer.ShowTime(track, assembly, 0)
            SetFrameText(1)
            SetScrubberAlpha(0)
        else
            UnloadPreview()
        end
    end)

    Trove:Connect(loopButton.MouseButton1Click, function(...): ...any
        SetLooping(not looping)

        -- Kept on the animation too, so it's saved with it when uploaded
        if previewSequence then
            previewSequence.Loop = looping
        end
    end)

    Trove:Connect(stepForward.MouseButton1Click, function()
        GoToFrame(currentFrame + 1)
    end)

    Trove:Connect(stepBackward.MouseButton1Click, function()
        GoToFrame(currentFrame - 1)
    end)

    -- Typing a frame number jumps there once the box is left, rather than on every digit
    Trove:Connect(frameBox.FocusLost, function()
        frameBox.Text = string.format(`%0{#frameTotal.Text}d`, frameBox.Text:gsub("%D", ""))
        const frame = tonumber(frameBox.Text)

        if frame then
            GoToFrame(frame)
        else
            SetFrameText(currentFrame)
        end
    end)

    Trove:Connect(frameBox:GetPropertyChangedSignal("Text"), function(...): ...any
        -- The playing track updates the number itself, which needs no checking
        if frameBox.Text == writtenFrameText then
            return
        end

        const num = tonumber(frameBox.Text)

        if num and num > keyframeCount then
            frameBox.Text = tostring(keyframeCount)
        elseif #frameBox.Text > #frameTotal.Text then
            frameBox.Text = string.rep("0", #frameTotal.Text)
        end
    end)

    Trove:Connect(scrubber.MouseButton1Down, function(x: number)
        MoveScrubber(x, true)
    end)

    Trove:Connect(scrubberButton.MouseButton1Down, function(x: number)
        MoveScrubber(x, false)
    end)

    Trove:Connect(scrubberContainer:GetPropertyChangedSignal("AbsoluteSize"), function(...): ...any
        ClampScrubber()
    end)

    Trove:Connect(animationNameBox:GetPropertyChangedSignal("Text"), function(...): ...any
        UpdateNameCondition()
        -- Back to the usual warning, in case an upload error replaced it
        if showingBetaDisclaimer then
            showingBetaDisclaimer = false
            disclaimerText.Text = OVERWRITE_DISCLAIMER
        end

        -- Shown only while the name matches an animation that would be overwritten
        if cachedAnimations[animationNameBox.Text] then
            disclaimerText:RemoveTag("hidden")
        else
            disclaimerText:AddTag("hidden")
        end
    end)

    Trove:Connect(uploadButton.MouseButton1Click, function(...): ...any
        if not previewSequence then
            return
        end

        -- Disabled while uploading, so it can't be clicked again until this one finishes
        SetButtonEnabled("upload-button", "uploading", false)

        const sequence = previewSequence
        const name = animationNameBox.Text
        const existingAnimation = cachedAnimations[name]
        const existingLabel = (existingAnimation and existingAnimation.node and existingAnimation.node.element) :: TextLabel?

        const animation = trovePoll:Add(task.spawn(function()
            local index = 1

            while true do
                if existingLabel then
                    existingLabel.Text = `:{LOADING_SEQUENCE[index + 1].icon}: Updating {name}...`
                end

                uploadButton.Text = `:{LOADING_SEQUENCE[index + 1].icon}: Uploading...`

                task.wait(LOADING_SEQUENCE[index + 1].duration)

                index = (index + 1) % #LOADING_SEQUENCE
            end
        end))

        -- Both return whether it worked, then the new asset's id (or the new version's number)
        const success, err, result, assetId = pcall(function(): (any, Enum.CreateAssetResult?, number?)
            if not existingAnimation then
                const result, assetId = AssetService:CreateAssetAsync(sequence, Enum.AssetType.Animation, {
                    Name = name
                })

                return nil, result, assetId
            else
                const result = AssetService:CreateAssetVersionAsync(sequence, Enum.AssetType.Animation, existingAnimation.animationId)

                return nil, result, nil
            end
        end)

        -- Finished, whether or not it worked: stop the loading animation and put the button back
        pcall(task.cancel, animation)
        troveAnimation:Clean()
        uploadButton.Text = UPLOAD_TEXT

        if existingLabel then
            existingLabel.Text = name
        end

        SetButtonEnabled("upload-button", "uploading", true)

        if success and result ~= Enum.CreateAssetResult.Success then
            warn(`Uploading the animation failed: {result}`)
            return
        end

        if success then
            if assetId then
                -- The new asset's name is already known, so listing it doesn't wait on looking it
                -- up, which can lag behind a brand new upload
                productNames[assetId] = name
            end

            -- The imported keyframes are saved now, so they're cleared rather than left to be
            -- applied again
            ClearSyncedData()

            -- A new animation can take a moment to show up in the user's list, so keep checking
            -- until it does. A new version of an existing one keeps its id, so the list stays as it is
            if not existingAnimation then
                RefreshUntilUploaded()
            end

            return
        end

        if not success then
            -- The error's wording isn't documented, so this matches the words it's likely to use.
            -- The full error is still printed, in case it needs adding to
            const message = tostring(err):lower()
            const needsBeta = message:find("beta", 1, true) ~= nil
                or message:find("not enabled", 1, true) ~= nil
                or message:find("not available", 1, true) ~= nil

            if needsBeta then
                -- Reset to the usual text once the name box changes (see its Text handler)
                showingBetaDisclaimer = true
                disclaimerText.Text = BETA_DISCLAIMER
                disclaimerText:RemoveTag("hidden")
            end

            warn(`Uploading the animation failed: {err}`)
        end
    end)

    -- Scrollers with the fit-scroll class grow to fit their content, up to a cap
    FitScroll.Start(Trove)
    task.defer(ClampScrubber)
    -- The box starts empty, which never fires a change
    UpdateNameCondition()
    -- Show the current selection straight away, rather than after it next changes
    OnSelectionChanged()
    UpdateAnimationsList()
end
