--!strict
--!native
--!optimize 2
-- Decodes keyframe data copied from the Kinetic Forge Blender exporter and
-- poses an assembly's AnimationConstraints with it.

const PluginTypes = require("./Types")
type Assembly = PluginTypes.Assembly

-- Must match the multipliers in the Blender exporter
local POSITION_SCALE = 10000
local ROTATION_SCALE = 100000

-- Must match ROOT_NAME in Skeleton
local ROOT_NAME = "KF_ROOT"

-- How far a dropped key may be from the straight line between the keys kept either side of it.
-- Checked after ApplyFit, so these are in Roblox's units
const POSITION_TOLERANCE = 1e-3 -- studs
const ROTATION_TOLERANCE = 1e-3 -- radians, about 0.06°

-- Starts the name of the Folder in a clip that records its bake's frame rate and frame count,
-- e.g. KF_FRAMES_24_240
const FRAMES_PREFIX = "KF_FRAMES_"

-- Studio plays a clip on a grid of steps this many per second, counted from the clip's start, and
-- blends in straight lines between them. A key between two steps is never shown as it is, only
-- blended between the steps either side (measured: a 24 fps key's pose was off by up to 2° on
-- fast frames). So keys are put on the steps instead, with values that blend exactly to the data
const PLAYBACK_RATE = 30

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

-- {px, py, pz, qx, qy, qz}, quantized to integers. The quaternion's w is dropped.
export type Keyframe = { number }

-- Each part's name mapped to its CFrame
export type Pose = { [string]: CFrame }

export type Animation = {
	fps: number,
	firstFrame: number,
	-- The last frame of the bake. Can be past the last key, since keyframe reduction removes
	-- settled keys at the end
	lastFrame: number,
	rest: Pose, -- each part on its first keyed frame, which matches the part as uploaded
	frames: { [number]: Pose },
}

-- How the importer turned and scaled the model relative to the data, found by FitToRig
export type RigFit = {
	rotation: CFrame,
	scale: number,
	offset: Vector3, -- where the data's origin landed in the rig
}

-- Each part's pose at every key time, keyed by time in seconds and then part name
export type KeyframePoses = { [number]: { [string]: CFrame } }

local KeyframeData = {
	-- How long the last ApplyAnimationDataToAssembly spent on each part of the build, for the
	-- Apply Keyframes diagnostic. nil until a clip has been built
	LastBuildTimings = nil :: string?,
}

-- Blender is Z-up and Roblox is Y-up. Must match how the Roblox importer places meshes,
-- which turns Blender's X and Y around, so (x, y, z) -> (-x, z, y). This is still a
-- rotation, so it also converts a quaternion's x, y, z.
local function ToRobloxAxes(x: number, y: number, z: number): (number, number, number)
	return -x, z, y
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

-- Returns the indices of the keys to keep, so that straight lines between them pass within
-- tolerance of every dropped key. Every dropped key in a stretch is checked, not just the ones
-- next to it, so the error can't add up past the tolerance the way repeated reductions do.
-- Keeps the same keys as the Blender add-on's straight-line pass (find_removable_keys), but in
-- one pass: `low` and `high` are the range of slopes from the anchor that still pass close
-- enough to every key since it (the "swinging door" algorithm)
const function ReduceLinear(times: { number }, values: { number }, tolerance: number): { number }
	const count = #times
	const kept = { 1 }
	if count == 1 then
		return kept
	end

	local anchor = 1
	local low, high = -math.huge, math.huge
	local k = 2

	while k <= count do
		const dt = times[k] - times[anchor]
		const dv = values[k] - values[anchor]
		const slope = dv / dt

		if slope < low or slope > high then
			-- A line to key k would miss a key in between, so the previous key has to stay.
			-- It becomes the new anchor, and k is checked again from there
			anchor = k - 1
			table.insert(kept, anchor)
			low, high = -math.huge, math.huge
			continue
		end

		-- Any later line from the anchor now also has to pass within tolerance of key k
		low = math.max(low, (dv - tolerance) / dt)
		high = math.min(high, (dv + tolerance) / dt)
		k += 1
	end

	-- The last key always stays, so the curve still holds its final pose and the clip keeps its length
	table.insert(kept, count)
	return kept
end

-- Where each sample time falls on the playback grid: the step at or before it, and how far it is
-- towards the next step (0 when it's on a step). Also whether the samples can all be hit exactly,
-- which needs them at least a step apart: Blender's frame rate no higher than PLAYBACK_RATE
const function GridPositions(times: { number }): ({ number }, { number }, boolean)
	const steps: { number } = {}
	const weights: { number } = {}
	local fits = true

	for i, time in times do
		const position = time * PLAYBACK_RATE
		-- A frame on a step can come out a hair either side of it
		const step = math.floor(position + 1e-6)
		const weight = position - step
		steps[i] = step
		weights[i] = if weight < 1e-6 then 0 else weight

		if i > 1 and (steps[i] + weights[i]) - (steps[i - 1] + weights[i - 1]) < 1 - 1e-6 then
			fits = false
		end
	end

	return steps, weights, fits
end

-- A part holds its first key before it and its last key after it. When an end key falls between
-- two steps, the step on the outside is part of its blend, and the curve holds that step's value
-- past the key, so it's pinned with an extra sample on it: both steps end up on the key's value,
-- and the hold is exact. The part then arrives at its last key up to a step early (and leaves its
-- first up to a step late), rather than holding a little past where it stopped forever.
-- Returns the samples with the pins added, and for each the index of the key it takes its value from
const function PinEnds(stepsIn: { number }, weightsIn: { number }): ({ number }, { number }, { number })
	const steps = table.clone(stepsIn)
	const weights = table.clone(weightsIn)
	const source: { number } = {}
	for i in stepsIn do
		source[i] = i
	end

	if weights[1] > 0 then
		table.insert(steps, 1, steps[1])
		table.insert(weights, 1, 0)
		table.insert(source, 1, 1)
	end

	if weights[#weights] > 0 then
		table.insert(steps, steps[#steps] + 1)
		table.insert(weights, 0)
		table.insert(source, #stepsIn)
	end

	return steps, weights, source
end

-- The value on every step from the first sample's to the last one's that, blended the way Studio
-- blends steps, gives exactly the sampled value at every sample time. There are more steps than
-- samples, so of all the ways to do that this takes the one closest to the plain straight lines
-- between the samples (which is what Studio would show without this):
--   g = n + Aᵀλ, where (AAᵀ)λ = d - An
-- n is the straight lines at each step, d the samples, and row i of A blends step steps[i] and the
-- one after it. Samples at least a step apart share at most one step with the next sample, so AAᵀ
-- is tridiagonal and solved in one pass each way. Returns the values in step order, from steps[1].
-- The samples' ends should already be pinned (PinEnds)
const function SolveGrid(steps: { number }, weights: { number }, values: { number }): { number }
	const count = #values
	const first = steps[1]
	const last = steps[count] + (if weights[count] > 0 then 1 else 0)

	-- n: straight lines between the samples, holding the first and last samples past the ends
	const grid: { number } = {}
	local i = 1
	for step = first, last do
		while i < count and steps[i + 1] + weights[i + 1] <= step do
			i += 1
		end

		const at = steps[i] + weights[i]
		if step <= at or i == count then
			grid[step - first + 1] = values[i]
		else
			const nextAt = steps[i + 1] + weights[i + 1]
			grid[step - first + 1] = values[i] + (values[i + 1] - values[i]) * (step - at) / (nextAt - at)
		end
	end

	-- AAᵀ's diagonal and the entries beside it, and d - An
	const diagonal: { number } = {}
	const beside: { number } = {} -- beside[i] links sample i and i + 1
	const rhs: { number } = {}

	for k = 1, count do
		const w = weights[k]
		const s = steps[k] - first + 1
		diagonal[k] = (1 - w) * (1 - w) + w * w
		rhs[k] = values[k] - ((1 - w) * grid[s] + (if w > 0 then w * grid[s + 1] else 0))

		-- Neighbouring samples share a step when the next one blends from the step after sample k's,
		-- or (a pinned first key) from the same step
		local shared = 0
		if k < count then
			const nextW = weights[k + 1]
			if steps[k + 1] == steps[k] then
				shared = (1 - w) * (1 - nextW) + w * nextW
			elseif steps[k + 1] == steps[k] + 1 then
				shared = w * (1 - nextW)
			end
		end
		beside[k] = shared
	end

	-- Thomas algorithm: eliminate forwards, then substitute back
	const upper: { number } = {}
	const solved: { number } = {}
	for k = 1, count do
		const below = if k > 1 then beside[k - 1] else 0
		const pivot = diagonal[k] - (if k > 1 then below * upper[k - 1] else 0)
		upper[k] = beside[k] / pivot
		solved[k] = (rhs[k] - (if k > 1 then below * solved[k - 1] else 0)) / pivot
	end
	for k = count - 1, 1, -1 do
		solved[k] -= upper[k] * solved[k + 1]
	end

	-- g = n + Aᵀλ
	for k = 1, count do
		const w = weights[k]
		const s = steps[k] - first + 1
		grid[s] += (1 - w) * solved[k]
		if w > 0 then
			grid[s + 1] += w * solved[k]
		end
	end

	return grid
end

-- SolveGrid for one position axis, with the ends pinned
const function FitToGrid(stepsIn: { number }, weightsIn: { number }, valuesIn: { number }): { number }
	const steps, weights, source = PinEnds(stepsIn, weightsIn)
	const values: { number } = {}
	for i, k in source do
		values[i] = valuesIn[k]
	end
	return SolveGrid(steps, weights, values)
end

-- Rotations as unit quaternions { w, x, y, z }, so they can be solved (and tested) without CFrames
export type Quat = { number }

const function QuatMul(a: Quat, b: Quat): Quat
	return {
		a[1] * b[1] - a[2] * b[2] - a[3] * b[3] - a[4] * b[4],
		a[1] * b[2] + a[2] * b[1] + a[3] * b[4] - a[4] * b[3],
		a[1] * b[3] - a[2] * b[4] + a[3] * b[1] + a[4] * b[2],
		a[1] * b[4] + a[2] * b[3] - a[3] * b[2] + a[4] * b[1],
	}
end

const function QuatInverse(q: Quat): Quat
	return { q[1], -q[2], -q[3], -q[4] }
end

const function QuatNormalize(q: Quat): Quat
	const length = math.sqrt(q[1] * q[1] + q[2] * q[2] + q[3] * q[3] + q[4] * q[4])
	return { q[1] / length, q[2] / length, q[3] / length, q[4] / length }
end

-- The rotation as a vector along its axis, as long as its angle in radians, the shorter way round
const function QuatLog(q: Quat): (number, number, number)
	local w, x, y, z = q[1], q[2], q[3], q[4]
	if w < 0 then
		w, x, y, z = -w, -x, -y, -z
	end

	const s = math.sqrt(x * x + y * y + z * z)
	if s < 1e-12 then
		return 2 * x, 2 * y, 2 * z
	end

	const scale = 2 * math.atan2(s, w) / s
	return x * scale, y * scale, z * scale
end

const function QuatExp(x: number, y: number, z: number): Quat
	const angle = math.sqrt(x * x + y * y + z * z)
	if angle < 1e-12 then
		return QuatNormalize({ 1, x / 2, y / 2, z / 2 })
	end

	const scale = math.sin(angle / 2) / angle
	return { math.cos(angle / 2), x * scale, y * scale, z * scale }
end

-- From a to b along the shortest rotation, like CFrame:Lerp, which is how Studio turns a part
-- between two playback steps
const function QuatSlerp(a: Quat, b: Quat, t: number): Quat
	if t == 0 then
		return a
	end
	const x, y, z = QuatLog(QuatMul(QuatInverse(a), b))
	return QuatMul(a, QuatExp(x * t, y * t, z * t))
end

-- How many rounds SolveRotations may take, and the miss (radians) it stops at. The miss shrinks by
-- a large factor each round, so this is rarely reached
const ROTATION_ROUNDS = 25
const ROTATION_PRECISION = 1e-9
-- A part still missing a key by more than this (radians, about 0.06°) once solved is warned about
const ROTATION_WARN_MISS = 1e-3

-- FitToGrid for rotations. Studio doesn't blend each Euler angle between two steps: it turns from
-- one step's rotation to the next along the shortest rotation (measured: near ±90° pitch the two
-- differ by up to 1.9°). So the steps are solved as rotations. They start on the shortest
-- rotations between the keys. Then each round works out how far each key's slerp misses it, as a
-- rotation vector, and spreads the misses over the steps with SolveGrid on each component (the
-- same smallest-change solve as positions), turning each step by its share. Returns the rotation
-- on every step, in step order from the first key's step
const function SolveRotations(stepsIn: { number }, weightsIn: { number }, keys: { Quat }): ({ Quat }, number)
	const steps, weights, source = PinEnds(stepsIn, weightsIn)
	const targets: { Quat } = {}
	for i, k in source do
		targets[i] = keys[k]
	end

	const count = #steps
	const first = steps[1]
	const last = steps[count] -- the last sample is always on a step once pinned

	-- Shortest rotations between the keys, holding the first and last past the ends
	local grid: { Quat } = {}
	local i = 1
	for step = first, last do
		while i < count and steps[i + 1] + weights[i + 1] <= step do
			i += 1
		end

		const at = steps[i] + weights[i]
		if step <= at or i == count then
			grid[step - first + 1] = targets[i]
		else
			const nextAt = steps[i + 1] + weights[i + 1]
			grid[step - first + 1] = QuatSlerp(targets[i], targets[i + 1], (step - at) / (nextAt - at))
		end
	end

	const missX: { number } = table.create(count)
	const missY: { number } = table.create(count)
	const missZ: { number } = table.create(count)

	-- How far each key's slerp misses it, as rotation vectors in the miss arrays. Returns the total
	-- of the squared misses and the worst one
	const function Measure(rotations: { Quat }): (number, number)
		local total, worst = 0, 0
		for k = 1, count do
			const s = steps[k] - first + 1
			const shown = if weights[k] > 0 then QuatSlerp(rotations[s], rotations[s + 1], weights[k]) else rotations[s]
			const x, y, z = QuatLog(QuatMul(QuatInverse(shown), targets[k]))
			missX[k], missY[k], missZ[k] = x, y, z
			const squared = x * x + y * y + z * z
			total += squared
			worst = math.max(worst, squared)
		end
		return total, worst
	end

	-- A part turning more than about 70° between frames, in a new direction each time, can make a
	-- full round overshoot (a step's shortest rotation flips to the other way round). So a round
	-- that leaves the total miss bigger is taken again at half the turn, and only rounds that
	-- shrink it are kept. The result is never worse than the shortest rotations it started from
	local total, worst = Measure(grid)
	local fraction = 1

	for _ = 1, ROTATION_ROUNDS do
		if worst < ROTATION_PRECISION * ROTATION_PRECISION or fraction < 1 / 64 then
			break
		end

		const turnX = SolveGrid(steps, weights, missX)
		const turnY = SolveGrid(steps, weights, missY)
		const turnZ = SolveGrid(steps, weights, missZ)

		while fraction >= 1 / 64 do
			const turned: { Quat } = table.create(#grid)
			for j, rotation in grid do
				turned[j] = QuatNormalize(QuatMul(rotation, QuatExp(turnX[j] * fraction, turnY[j] * fraction, turnZ[j] * fraction)))
			end

			const turnedTotal, turnedWorst = Measure(turned)
			if turnedTotal < total then
				grid, total, worst = turned, turnedTotal, turnedWorst
				-- Back up towards a full round after a good one
				fraction = math.min(1, fraction * 2)
				break
			end

			fraction /= 2
		end
	end

	-- Also the worst miss left, in radians, so parts that couldn't be solved exactly can be reported
	return grid, math.sqrt(worst)
end

-- Straight from the rotation matrix, using whichever of w, x, y, z is largest to divide by, so it's
-- exact at every angle. Going through ToAxisAngle isn't: its axis is unreliable at a half turn
-- (180°, where the matrix's skew part is zero), which put a key solved there up to 45° off
const function CFrameToQuat(cframe: CFrame): Quat
	const _, _, _, r00, r01, r02, r10, r11, r12, r20, r21, r22 = cframe:GetComponents()
	const trace = r00 + r11 + r22

	if trace > 0 then
		const s = math.sqrt(trace + 1) * 2
		return QuatNormalize({ s / 4, (r21 - r12) / s, (r02 - r20) / s, (r10 - r01) / s })
	elseif r00 > r11 and r00 > r22 then
		const s = math.sqrt(1 + r00 - r11 - r22) * 2
		return QuatNormalize({ (r21 - r12) / s, s / 4, (r01 + r10) / s, (r02 + r20) / s })
	elseif r11 > r22 then
		const s = math.sqrt(1 + r11 - r00 - r22) * 2
		return QuatNormalize({ (r02 - r20) / s, (r01 + r10) / s, s / 4, (r12 + r21) / s })
	else
		const s = math.sqrt(1 + r22 - r00 - r11) * 2
		return QuatNormalize({ (r10 - r01) / s, (r02 + r20) / s, (r12 + r21) / s, s / 4 })
	end
end

const function QuatToCFrame(q: Quat): CFrame
	return CFrame.new(0, 0, 0, q[2], q[3], q[4], q[1])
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

	-- The exporter flips the quaternion so w is never negative, so w can be rebuilt from the unit
	-- length. Near a half turn rounding can push x² + y² + z² past 1, leaving w at 0 and the
	-- quaternion a little too long, so it's normalised rather than just clamped
	const qw = math.sqrt(math.max(0, 1 - qx * qx - qy * qy - qz * qz))
	const length = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)

	return CFrame.new(px, py, pz, qx / length, qy / length, qz / length, qw / length)
end

-- Parses the string pasted from Blender. Errors if it isn't valid JSON.
function KeyframeData.Decode(raw: { fps: number, frameEnd: number?, collection: string, count: number, objects: { string }, frames: { any } }): Animation
	-- local raw = HttpService:JSONDecode(json)
	-- if type(raw) ~= "table" or type(raw.fps) ~= "number" or type(raw.frames) ~= "table" then
	-- 	error("Keyframe data must be {fps, frames}. Re-export it from Blender.", 2)
	-- end

	local animation: Animation = {
		fps = raw.fps,
		firstFrame = math.huge,
		lastFrame = -math.huge,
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
		animation.lastFrame = math.max(animation.lastFrame, frame)
	end

	-- Through the end of the bake, which exports from before it was sent don't give
	if raw.frameEnd then
		animation.lastFrame = math.max(animation.lastFrame, raw.frameEnd)
	end

	-- Every key is used exactly as exported. Keys used to be snapped to the part's previous pose
	-- across a gap when the two were within CFrame:FuzzyEq(1e-2), to stop a resting part drifting
	-- by the export's rounding (about 1e-4). But reduced keys are sparse and a slow part's next key
	-- is often that close while really different, so keyed frames played up to 0.14 studs and
	-- 0.57° (the 0.01 rad epsilon) off their data. Rounding drift is far below the curves' own
	-- tolerance, so nothing needs snapping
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
		lastFrame = animation.lastFrame,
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

-- The frame rate and number of frames of the bake a clip was built from, read from the Folder
-- ApplyAnimationDataToAssembly adds. nil for clips made before it was added, or elsewhere
function KeyframeData.GetFrames(clip: Instance): (number?, number?)
	for _, child in clip:GetChildren() do
		if child:IsA("Folder") and string.sub(child.Name, 1, #FRAMES_PREFIX) == FRAMES_PREFIX then
			const fps, count = string.match(child.Name, "^" .. FRAMES_PREFIX .. "([%d%.]+)_(%d+)$")
			const fpsNumber, countNumber = tonumber(fps), tonumber(count)
			if fpsNumber and countNumber and fpsNumber > 0 and countNumber > 0 then
				return fpsNumber, countNumber
			end
		end
	end

	return nil, nil
end

-- Builds a CurveAnimation from the animation. It mirrors the Pose tree: a root Folder with one
-- Folder per part, each holding a Position and a Rotation curve. Writing the curves directly,
-- rather than Poses, sets exactly which Euler angles get interpolated, so nothing spins the long way.
-- Also returns the poses written to the curves, so callers can use them without reading the
-- curves back, which is far slower
function KeyframeData.ApplyAnimationDataToAssembly(animation: Animation, assembly: Model): (CurveAnimation, KeyframePoses)
	-- Diagnostic: the time spent in each part of the build, kept in LastBuildTimings
	const started = os.clock()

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

	-- Records the bake's frame rate and length in the clip itself (see GetFrames), since its keys
	-- are on Studio's playback steps rather than Blender's frames. In the name, as the one thing
	-- an uploaded clip is sure to keep. It has no curves, so it doesn't animate anything
	const frames = Instance.new("Folder")
	frames.Name = `{FRAMES_PREFIX}{animation.fps}_{animation.lastFrame - animation.firstFrame + 1}`
	frames.Parent = clip

	-- In order, so each part's rotation can follow on from its rotation on the previous frame
	const frameOrder: { number } = {}
	for frameNum in animation.frames do
		table.insert(frameOrder, frameNum)
	end
	table.sort(frameOrder)

	-- Values are collected per part first, then each axis is reduced on its own before its keys
	-- are inserted. The export keys all six values whenever any one changes, so this drops the
	-- keys an axis doesn't need, which cuts the InsertKey calls that take most of the time
	type PartCurves = {
		position: { FloatCurve },
		rotation: { FloatCurve },
		previousAngles: Vector3?,
		name: string,
		times: { number },
		values: { { number } }, -- px, py, pz, rx, ry, rz
		rotations: { Quat }, -- the same rotations as rx, ry, rz, for solving on the playback steps
	}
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
			name = name,
			times = {},
			values = { {}, {}, {}, {}, {}, {} },
			rotations = {},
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
			table.insert(curves.times, time)
			table.insert(curves.values[1], position.X)
			table.insert(curves.values[2], position.Y)
			table.insert(curves.values[3], position.Z)
			table.insert(curves.values[4], angles.X)
			table.insert(curves.values[5], angles.Y)
			table.insert(curves.values[6], angles.Z)
			table.insert(curves.rotations, CFrameToQuat(cframe))
		end
	end

	const collected = os.clock()
	local solveTime, insertTime, keyCount, partCount = 0, 0, 0, 0
	-- Parts whose rotations couldn't be put exactly on their keys, with how far off they are
	const unsolved: { string } = {}

	for _, curves in partCurves do
		partCount += 1
		local clock = os.clock()

		-- Keyed on the playback grid's steps, so every frame plays back exactly. Frame rates above
		-- PLAYBACK_RATE have more frames than steps, so those are keyed on their frames as before
		const steps, weights, fitsGrid = GridPositions(curves.times)
		local keyTimes = curves.times
		-- Each step's Euler angles, from rotations solved as rotations (see SolveRotations)
		local stepAngles: { { number } }? = nil

		if fitsGrid then
			keyTimes = {}
			const last = steps[#steps] + (if weights[#weights] > 0 then 1 else 0)
			for step = steps[1], last do
				table.insert(keyTimes, step / PLAYBACK_RATE)
			end

			-- Each step's Euler angles only have to give its rotation exactly, since Studio turns
			-- between steps by the shortest rotation, whatever the angles do. Unwrapped from step to
			-- step, so the curves are as straight as they can be and reduce well
			const angles: { { number } } = { {}, {}, {} }
			local previous: Vector3? = nil
			const rotations, miss = SolveRotations(steps, weights, curves.rotations)
			if miss > ROTATION_WARN_MISS then
				table.insert(unsolved, `{curves.name} ({string.format("%.1f", math.deg(miss))}°)`)
			end

			for _, rotation in rotations do
				const unwrapped = UnwrapEuler(QuatToCFrame(rotation), previous)
				previous = unwrapped
				table.insert(angles[1], unwrapped.X)
				table.insert(angles[2], unwrapped.Y)
				table.insert(angles[3], unwrapped.Z)
			end
			stepAngles = angles
		end

		for axis = 1, 6 do
			const isPosition = axis <= 3
			const curve = if isPosition then curves.position[axis] else curves.rotation[axis - 3]
			const values = if not fitsGrid then curves.values[axis]
				elseif isPosition then FitToGrid(steps, weights, curves.values[axis])
				else (stepAngles :: { { number } })[axis - 3]
			const tolerance = if isPosition then POSITION_TOLERANCE else ROTATION_TOLERANCE

			-- Each kept key's line passes within tolerance of every dropped step, so a frame blended
			-- from two steps stays within tolerance too
			const kept = ReduceLinear(keyTimes, values, tolerance)

			local now = os.clock()
			solveTime += now - clock
			clock = now

			for _, index in kept do
				curve:InsertKey(FloatCurveKey.new(keyTimes[index], values[index], LINEAR))
			end

			now = os.clock()
			insertTime += now - clock
			clock = now
			keyCount += #kept
		end
	end

	if #unsolved > 0 then
		warn(`{#unsolved} parts turn too fast between frames to play exactly on their keys (shortest `
			.. `rotations between Studio's 1/30 s steps become ambiguous past about 70° a frame). Worst miss `
			.. `per part: {table.concat(unsolved, ", ")}`)
	end

	KeyframeData.LastBuildTimings = string.format(
		"fit and collect %.3fs, solve and reduce %.3fs, insert %d keys on %d parts %.3fs",
		collected - started, solveTime, keyCount, partCount, insertTime
	)

	return clip, poses
end

return KeyframeData
