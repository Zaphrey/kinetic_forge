--!strict
--!native
--!optimize 2
-- Decodes keyframe data copied from the Kinetic Forge Blender exporter and
-- poses an assembly's AnimationConstraints with it.

local HttpService = game:GetService("HttpService")

const PluginTypes = require("./Types")
type Assembly = PluginTypes.Assembly

-- Must match the multipliers in the Blender exporter
local POSITION_SCALE = 10000
local ROTATION_SCALE = 100000

-- Must match ROOT_NAME in Skeleton
local ROOT_NAME = "KF_ROOT"

-- {px, py, pz, qx, qy, qz}, quantized to integers. The quaternion's w is dropped.
export type Keyframe = { number }

-- Each part's name mapped to its CFrame
export type Pose = { [string]: CFrame }

export type Animation = {
	fps: number,
	firstFrame: number,
	rest: Pose, -- each part on its first keyed frame, which matches the part as uploaded
	frames: { [number]: Pose },
}

-- How the importer turned and scaled the model relative to the data, found by FitToRig
export type RigFit = {
	rotation: CFrame,
	scale: number,
	offset: Vector3, -- where the data's origin landed in the rig
}

local KeyframeData = {}

-- The 24 rotations that only swap and flip axes. Each importer converts Blender's axes with
-- one of these, so trying them all finds the right one for whichever importer was used.
local AXIS_ROTATIONS: { CFrame } = {}
do
	local axes = { Vector3.xAxis, -Vector3.xAxis, Vector3.yAxis, -Vector3.yAxis, Vector3.zAxis, -Vector3.zAxis }

	for _, right in axes do
		for _, up in axes do
			if math.abs(right:Dot(up)) < 0.5 then
				-- fromMatrix works out Z from X and Y, so every result is a rotation, not a mirror
				table.insert(AXIS_ROTATIONS, CFrame.fromMatrix(Vector3.zero, right, up))
			end
		end
	end
end

-- Blender is Z-up and Roblox is Y-up. Must match how the Roblox importer places meshes,
-- which turns Blender's X and Y around, so (x, y, z) -> (-x, z, y). This is still a
-- rotation, so it also converts a quaternion's x, y, z.
local function ToRobloxAxes(x: number, y: number, z: number): (number, number, number)
	return -x, z, y
end

function KeyframeData.ToCFrame(keyframe: Keyframe): CFrame
	local px, py, pz = ToRobloxAxes(
		keyframe[1] / POSITION_SCALE,
		keyframe[2] / POSITION_SCALE,
		keyframe[3] / POSITION_SCALE
	)

	local qx, qy, qz = ToRobloxAxes(
		keyframe[4] / ROTATION_SCALE,
		keyframe[5] / ROTATION_SCALE,
		keyframe[6] / ROTATION_SCALE
	)

	-- The exporter flips the quaternion so w is never negative, so w can be rebuilt
	-- from the unit length. Rounding can push the sum just over 1, hence the max.
	local qw = math.sqrt(math.max(0, 1 - qx * qx - qy * qy - qz * qz))
	-- The magnitude of the vector part is equivalent to math.sin(theta / 2)
	const s = math.sqrt(qx * qx + qy * qy + qz * qz)
	-- print(s)
	-- Check if s is close to zero. If so, then just return the position to avoid NaNs
	if s < 1e-6 then
		return CFrame.new(px, py, pz)
	end

	-- Get the axis and angle. Divide axis by s to undo 
	-- the scaling that was applied when the quaternion was created.
	const axis = Vector3.new(qx, qy, qz) / s
	const angle = 2 * math.atan2(s, qw)

	return (CFrame.new(px, py, pz) * CFrame.fromAxisAngle(axis, angle))--:Orthonormalize()
end

-- Parses the string pasted from Blender. Errors if it isn't valid JSON.
function KeyframeData.Decode(raw: { fps: number, collection: string, count: number, objects: { string }, frames: { any } }): Animation
	-- local raw = HttpService:JSONDecode(json)
	-- if type(raw) ~= "table" or type(raw.fps) ~= "number" or type(raw.frames) ~= "table" then
	-- 	error("Keyframe data must be {fps, frames}. Re-export it from Blender.", 2)
	-- end

	local animation: Animation = {
		fps = raw.fps,
		firstFrame = math.huge,
		rest = {},
		frames = {},
	}
	-- JSON tables have no order, so track each part's earliest frame to find its rest pose
	local firstFrames: { [string]: number } = {}

	for frameKey, keyframes in raw.frames do
		-- print(frameKey, keyframes)
		-- JSON object keys are always strings
		local frame = tonumber(frameKey) :: number
		local pose: Pose = {}

		for nameKey, keyframe in keyframes do
			const name = raw.objects[nameKey]

			if type(keyframe) ~= "table" or #keyframe ~= 6 then
				error(`Frame {frameKey}, part {name}: expected [px, py, pz, qx, qy, qz]`, 2)
			end

			local cframe = KeyframeData.ToCFrame(keyframe)
			pose[name] = cframe

			if frame < (firstFrames[name] or math.huge) then
				firstFrames[name] = frame
				animation.rest[name] = cframe
			end
		end

		animation.frames[frame] = pose
		animation.firstFrame = math.min(animation.firstFrame, frame)
	end

	-- Keyframe reduction (and Blender's bake) remove keys that don't change anything, so a gap with
	-- the same pose on both sides means the part was holding still. The key that ends the gap is
	-- given the exact pose from before it, so the stretch doesn't drift by the export's rounding.
	-- The gap itself is left empty: the curves interpolate between the two identical keys, and hold
	-- a part's last key to the end of the clip, so filling them would only add keys that undo the
	-- reduction. Gaps where the pose changes, like a hand-keyed object, are left to interpolate.
	local frameOrder: { number } = {}
	for frame in animation.frames do
		table.insert(frameOrder, frame)
	end
	table.sort(frameOrder)

	-- Each part's last keyed pose, and the index in frameOrder it was keyed on
	local lastPose: Pose = {}
	local lastIndex: { [string]: number } = {}

	for index, frame in frameOrder do
		local pose = animation.frames[frame]

		for name, cframe in pose do
			const previous = lastIndex[name]
			-- 0.01 allows for rounding in the export, which near a 180° turn makes equal poses
			-- differ by up to about 0.004. Only across a gap, so a part creeping a little each
			-- frame isn't held still
			if previous and previous < index - 1 and lastPose[name]:FuzzyEq(cframe, 1e-2) then
				pose[name] = lastPose[name]
				cframe = lastPose[name]
			end

			lastPose[name] = cframe
			lastIndex[name] = index
		end
	end

	return animation
end

-- Maps each part's name to the AnimationConstraint that drives it. The driven part
-- is the one holding Attachment1.
function KeyframeData.GetConstraints(assembly: Model): { [string]: AnimationConstraint }
	local primaryPart = assembly.PrimaryPart
	if not primaryPart or primaryPart.Name ~= ROOT_NAME then
		error(`{assembly:GetFullName()} has no {ROOT_NAME} primary part. Generate its skeleton first.`, 2)
	end

	local constraints: { [string]: AnimationConstraint } = {}

	for _, descendant in assembly:GetDescendants() do
		if not descendant:IsA("AnimationConstraint") then
			continue
		end

		local attachment1 = descendant.Attachment1
		local part1 = attachment1 and attachment1.Parent
		if part1 then
			constraints[part1.Name] = descendant
		end
	end

	return constraints
end

-- Checks that a model is a rig keyframes can be played on: it has the root part and Animator
-- that Skeleton.Generate adds, and a joint driving every part named in objectNames (the objects
-- in the synced animation). Returns the model typed as an Assembly when it's valid, otherwise nil
-- and a short reason that can be shown to the user.
function KeyframeData.ValidateRig(model: Model, objectNames: { string }?): (Assembly?, {string})
	const primaryPart = model.PrimaryPart
	const warnings = {}

	if not primaryPart or primaryPart.Name ~= ROOT_NAME then
		return nil, {"No Skeleton: Generate One First"}
	end

	const controller = model:FindFirstChild("AnimationController")
	if not controller or not controller:IsA("AnimationController") or not controller:FindFirstChildOfClass("Animator") then
		return nil, {"No Animator: Generate Skeleton Again"}
	end

	if objectNames then
		const constraints = KeyframeData.GetConstraints(model)
		-- local missing = 0
		-- local firstMissing: string? = nil

		for _, name in objectNames do
			if not constraints[name] then
				-- missing += 1
				-- firstMissing = firstMissing or name
				table.insert(warnings, `Missing Joint: {name}`)
			end
		end

		-- if missing == 1 then
		-- 	return model :: Assembly, `Missing Joint: {firstMissing}`
		-- elseif missing > 1 then
		-- 	return model :: Assembly, `Missing {missing} Joints (e.g. {firstMissing})`
		-- end
	end

	return model :: Assembly, warnings
end

-- Finds how the importer turned and scaled the model, by matching where each part starts in
-- the data to where its joint sits in the rig. Needs at least 3 parts to tell the axes apart.
function KeyframeData.FitToRig(animation: Animation, constraints: { [string]: AnimationConstraint }): RigFit?
	local from: { Vector3 } = {}
	local to: { Vector3 } = {}

	for name, rest in animation.rest do
		local constraint = constraints[name]
		local attachment0 = constraint and constraint.Attachment0

		if attachment0 then
			table.insert(from, rest.Position)
			table.insert(to, attachment0.WorldPosition)
		end
	end

	if #from < 3 then
		return nil
	end

	-- Compare the shapes around their centres, so where the model was placed doesn't matter
	local fromCentre, toCentre = Vector3.zero, Vector3.zero
	for i = 1, #from do
		fromCentre += from[i]
		toCentre += to[i]
	end
	fromCentre /= #from
	toCentre /= #to

	local spread = 0
	for i = 1, #from do
		local p = from[i] - fromCentre
		spread += p:Dot(p)
	end

	if spread == 0 then
		return nil
	end

	local best: RigFit? = nil
	local bestError = math.huge

	for _, rotation in AXIS_ROTATIONS do
		-- The scale that best fits this rotation, by least squares
		local dot = 0
		for i = 1, #from do
			dot += rotation:VectorToWorldSpace(from[i] - fromCentre):Dot(to[i] - toCentre)
		end

		local scale = dot / spread
		if scale <= 0 then
			continue
		end

		local fitError = 0
		for i = 1, #from do
			local miss = (to[i] - toCentre) - rotation:VectorToWorldSpace(from[i] - fromCentre) * scale
			fitError += miss:Dot(miss)
		end

		if fitError < bestError then
			bestError = fitError
			best = {
				rotation = rotation,
				scale = scale,
				offset = toCentre - rotation:VectorToWorldSpace(fromCentre) * scale,
			}
		end
	end

	return best
end

-- Turns and scales every pose by the fit, so the data matches the rig. Rotations are turned
-- into the rig's axes too, rather than just moved, so they spin about the right axes.
function KeyframeData.ApplyFit(animation: Animation, fit: RigFit): Animation
	local function Convert(cframe: CFrame): CFrame
		local position = fit.rotation:VectorToWorldSpace(cframe.Position) * fit.scale
		return CFrame.new(position) * (fit.rotation * cframe.Rotation * fit.rotation:Inverse())
	end

	local fitted: Animation = {
		fps = animation.fps,
		firstFrame = animation.firstFrame,
		rest = {},
		frames = {},
	}

	for name, cframe in animation.rest do
		fitted.rest[name] = Convert(cframe)
	end

	for frame, pose in animation.frames do
		local fittedPose: Pose = {}
		for name, cframe in pose do
			fittedPose[name] = Convert(cframe)
		end
		fitted.frames[frame] = fittedPose
	end

	return fitted
end

-- Poses every part that has a keyframe on this frame. Transforms are relative to
-- each part's rest pose, which assumes the skeleton places Attachment0 at the part's
-- rest offset from its parent part and leaves Attachment1 at the part's origin.
function KeyframeData.ApplyFrame(constraints: { [string]: AnimationConstraint }, animation: Animation, frame: number)
	local pose = animation.frames[frame]
	if not pose then
		return
	end

	for name, cframe in pose do
		local constraint = constraints[name]

		if constraint then
			constraint.Transform = animation.rest[name]:Inverse() * cframe
		end
	end
end

-- v moved by whole turns so it's as close as possible to previous
const function NearestTurn(v: number, previous: number): number
	return v + 2 * math.pi * math.round((previous - v) / (2 * math.pi))
end

-- The rotation as XYZ Euler angles, picked to follow on from the previous frame's. Every rotation
-- has two Euler sets, (x, y, z) and (x + pi, pi - y, z + pi), and any angle can move by whole turns.
-- ToEulerAnglesXYZ picks one set within +-180°, so a part turning past that boundary would jump
-- by 360° between frames and spin the long way when interpolated. Choosing the set and turns that
-- move least from the previous frame keeps every curve continuous.
const function UnwrapEuler(cframe: CFrame, previous: Vector3?): Vector3
	const x, y, z = cframe:ToEulerAnglesXYZ()
	if not previous then
		return Vector3.new(x, y, z)
	end

	const a = Vector3.new(NearestTurn(x, previous.X), NearestTurn(y, previous.Y), NearestTurn(z, previous.Z))
	const b = Vector3.new(NearestTurn(x + math.pi, previous.X), NearestTurn(math.pi - y, previous.Y), NearestTurn(z + math.pi, previous.Z))

	const da, db = a - previous, b - previous
	if math.abs(da.X) + math.abs(da.Y) + math.abs(da.Z) <= math.abs(db.X) + math.abs(db.Y) + math.abs(db.Z) then
		return a
	end
	return b
end

-- Adds three FloatCurves named X, Y and Z under the curve and returns them in that order
const function AddAxisCurves(parent: Instance): { FloatCurve }
	const curves = {}
	for _, axis in { "X", "Y", "Z" } do
		const curve = Instance.new("FloatCurve")
		curve.Name = axis
		curve.Parent = parent
		table.insert(curves, curve)
	end
	return curves
end

-- Each part's pose at every key time, keyed by time in seconds and then part name
export type KeyframePoses = { [number]: { [string]: CFrame } }

-- Builds a CurveAnimation from the animation. It mirrors the Pose tree: a root Folder with one
-- Folder per part, each holding a Position and a Rotation curve. Writing the curves directly,
-- rather than Poses, sets exactly which Euler angles get interpolated, so nothing spins the long way.
-- Also returns the poses written to the curves, so callers can use them without reading the
-- curves back, which is far slower
function KeyframeData.ApplyAnimationDataToAssembly(animation: Animation, assembly: Model): (CurveAnimation, KeyframePoses)
	-- Also errors if the assembly has no skeleton
	const constraints = KeyframeData.GetConstraints(assembly)

	-- Match the data to however the importer turned and scaled this model
	const fit = KeyframeData.FitToRig(animation, constraints)
	if fit then
		animation = KeyframeData.ApplyFit(animation, fit)
	end

	const clip = Instance.new("CurveAnimation")
	clip.Name = assembly.Name
	-- A simulation plays once and stays on its last frame
	clip.Loop = false

	const rootFolder = Instance.new("Folder")
	rootFolder.Name = ROOT_NAME
	rootFolder.Parent = clip

	-- In order, so each part's rotation can follow on from its rotation on the previous frame
	const frameOrder: { number } = {}
	for frameNum in animation.frames do
		table.insert(frameOrder, frameNum)
	end
	table.sort(frameOrder)

	type PartCurves = { position: { FloatCurve }, rotation: { FloatCurve }, previousAngles: Vector3? }
	const partCurves: { [string]: PartCurves } = {}

	const function GetPartCurves(name: string): PartCurves
		const existing = partCurves[name]
		if existing then
			return existing
		end

		const folder = Instance.new("Folder")
		folder.Name = name
		folder.Parent = rootFolder

		const position = Instance.new("Vector3Curve")
		position.Name = "Position"
		position.Parent = folder

		const rotation = Instance.new("EulerRotationCurve")
		rotation.Name = "Rotation"
		rotation.RotationOrder = Enum.RotationOrder.XYZ
		rotation.Parent = folder

		const curves: PartCurves = {
			position = AddAxisCurves(position),
			rotation = AddAxisCurves(rotation),
			previousAngles = nil,
		}
		partCurves[name] = curves
		return curves
	end

	-- Blender gives a sample on every frame, so straight lines between them are enough, and
	-- don't overshoot like cubic keys can
	const LINEAR = Enum.KeyInterpolationMode.Linear

	const poses: KeyframePoses = {}

	for _, frameNum in frameOrder do
		const frame = animation.frames[frameNum]
		-- Shift so the clip starts at 0 even if Blender's first key isn't on frame 0
		const time = (frameNum - animation.firstFrame) / animation.fps
		const timePoses: { [string]: CFrame } = {}
		poses[time] = timePoses

		for objName, objCFrame in frame do
			-- Skip parts the rig has no joint for
			if not constraints[objName] then
				continue
			end

			-- Same rest-relative offset ApplyFrame writes to Transform
			const cframe = animation.rest[objName]:Inverse() * objCFrame
			timePoses[objName] = cframe
			const curves = GetPartCurves(objName)
			const angles = UnwrapEuler(cframe, curves.previousAngles)
			curves.previousAngles = angles

			const position = cframe.Position
			curves.position[1]:InsertKey(FloatCurveKey.new(time, position.X, LINEAR))
			curves.position[2]:InsertKey(FloatCurveKey.new(time, position.Y, LINEAR))
			curves.position[3]:InsertKey(FloatCurveKey.new(time, position.Z, LINEAR))

			curves.rotation[1]:InsertKey(FloatCurveKey.new(time, angles.X, LINEAR))
			curves.rotation[2]:InsertKey(FloatCurveKey.new(time, angles.Y, LINEAR))
			curves.rotation[3]:InsertKey(FloatCurveKey.new(time, angles.Z, LINEAR))
		end
	end

	return clip, poses
end

-- Prints how the data was fitted to the rig, and warns about parts that still start in the
-- wrong place after fitting, or have no joint.
function KeyframeData.CheckRig(animation: Animation, assembly: Model)
	const constraints = KeyframeData.GetConstraints(assembly)
	const fit = KeyframeData.FitToRig(animation, constraints)

	if not fit then
		warn("Fewer than 3 parts match the rig, so the axes and scale can't be fitted. Using the data as it is.")
	else
		const x, y, z = fit.rotation:ToOrientation()
		print(`Fitted the data to the rig: turned ({math.round(math.deg(x))}, {math.round(math.deg(y))}, {math.round(math.deg(z))}) deg, scale {math.round(fit.scale * 1000) / 1000}`)
	end

	local worstName, worstMiss = nil, 0

	for name, rest in animation.rest do
		const constraint = constraints[name]
		const attachment0 = constraint and constraint.Attachment0
		if not attachment0 then
			--warn(`{name}: no joint in the rig`)
			continue
		end

		if fit then
			-- The root is anchored, so this is the rest position however far the clip has played
			const expected = fit.offset + fit.rotation:VectorToWorldSpace(rest.Position) * fit.scale
			const miss = (attachment0.WorldPosition - expected).Magnitude

			if miss > worstMiss then
				worstName, worstMiss = name, miss
			end
		end
	end

	-- Small misses are rounding. Large ones mean a part doesn't match its Blender object.
	if worstName and worstMiss > 0.05 then
		warn(`{worstName} starts {math.round(worstMiss * 1000) / 1000} studs from where the data puts it, the furthest of any part`)
	end
end

return KeyframeData
