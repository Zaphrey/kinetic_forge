--!strict
--!native
--optimize 2

const AnimationClipProvider = game:GetService("AnimationClipProvider")
local RunService = game:GetService("RunService")

local Trove = require("./Trove")
local Types = require("./Types")

-- Tracks that stop on their last frame instead of starting over (see SetLooped). Weak keys, so
-- tracks that are done with drop out
const holdAtEnd: { [AnimationTrack]: boolean? } = setmetatable({}, { __mode = "k" }) :: any

-- How far short of the end a track that doesn't loop is held. A looped track sitting exactly on
-- its length shows its first frame
const END_MARGIN = 1e-3

local Player = {}

-- Loads the sequence as a track on the assembly's Animator, inside a new Trove that's itself
-- inside the given one. Cleaning either Trove (e.g. on reload) puts the pieces back and removes
-- the track.
local function LoadTrack(sequence: AnimationClip, assembly: Types.Assembly, trove: Trove.Trove): (AnimationTrack, Trove.Trove)
    -- A temporary id for previewing the clip without uploading it. AnimationClipProvider replaces
    -- the deprecated KeyframeSequenceProvider, and takes CurveAnimations as well as KeyframeSequences.
    -- It may give back a string or a Content value depending on the engine version, so both work
    const registered = AnimationClipProvider:RegisterAnimationClip(sequence) :: any
    const animation = Instance.new("Animation")
    animation.AnimationId = if typeof(registered) == "string" then registered else registered.Uri
    const animator = assembly.AnimationController.Animator
    const track = animator:LoadAnimation(animation)

    const animTrove = trove:Extend()
    animTrove:Add(animation)
    animTrove:Add(function()
        -- In Edit mode, stopping a track leaves the pieces wherever it last posed them, and only
        -- stepping the Animator moves them. So show the first frame, the rest pose, before stopping.
        -- pcall, since the rig may have been deleted by the time this runs.
        pcall(function()
            if not track.IsPlaying then
                track:Play(0)
            end
            track.TimePosition = 0
            track:AdjustSpeed(0)
            animator:StepAnimations(0)
        end)

        -- Stop(0) skips the fade-out. Nothing steps it to the end in Edit mode, so a fading track
        -- would keep blending into whatever plays next.
        track:Stop(0)
    end)

    return track, animTrove
end

-- Poses the assembly on the sequence's first frame and holds it there. Poses are relative to each
-- piece's first-frame position, so this puts every piece back where the rig was generated.
function Player.ShowFirstFrame(sequence: AnimationClip, assembly: Types.Assembly, trove: Trove.Trove): (Trove.Trove, AnimationTrack)
    const track, animTrove = LoadTrack(sequence, assembly, trove)

    track:Play(0)
    track.TimePosition = 0
    track:AdjustSpeed(0)

    -- Pieces only move in Edit mode when the Animator is stepped
    assembly.AnimationController.Animator:StepAnimations(0)

    return animTrove, track
end

-- Pauses the track and holds it on the given time, in seconds. Pieces only move in Edit mode when
-- the Animator is stepped, so it's stepped by nothing to show the new pose straight away
function Player.ShowTime(track: AnimationTrack, assembly: Types.Assembly, time: number)
    if not track.IsPlaying then
        track:Play(0)
    end

    track:AdjustSpeed(0)
    -- Length is 0 until the clip has loaded, so only clamp once it's known
    track.TimePosition = if track.Length > 0 then math.clamp(time, 0, track.Length) else math.max(time, 0)
    assembly.AnimationController.Animator:StepAnimations(0)
end

function Player.LoadSequence(sequence: AnimationClip, assembly: Types.Assembly, trove: Trove.Trove): (Trove.Trove, AnimationTrack)
    const track, animTrove = LoadTrack(sequence, assembly, trove)
    const animator = assembly.AnimationController.Animator

    track.Looped = true
    track:Play()

    animTrove:Add(RunService.RenderStepped:Connect(function(dt: number)
        const speed = track.Speed

        -- Repeat off: stop on the last frame (or the first, playing backwards) rather than wrapping
        if holdAtEnd[track] and speed ~= 0 and track.Length > 0 then
            const nextTime = track.TimePosition + dt * speed

            if nextTime >= track.Length - END_MARGIN or nextTime <= 0 then
                track:AdjustSpeed(0)
                track.TimePosition = if speed > 0 then track.Length - END_MARGIN else 0
                animator:StepAnimations(0)
                return
            end
        end

        animator:StepAnimations(dt)
    end))

    return animTrove, track
end

-- Whether the track starts over when it reaches its end (or its start, playing backwards), or
-- stops there. The track itself always loops, so it's never stopped by the engine and keeps its
-- pose; stopping at the end is done in LoadSequence's step instead
function Player.SetLooped(track: AnimationTrack, looped: boolean)
    holdAtEnd[track] = if looped then nil else true
end

-- Whether a track that doesn't loop has run to the end it's playing towards, so playing on in the
-- same direction should start it over
function Player.IsAtEnd(track: AnimationTrack, direction: number): boolean
    if track.Length == 0 then
        return false
    end

    return if direction > 0
        then track.TimePosition >= track.Length - END_MARGIN * 2
        else track.TimePosition <= END_MARGIN
end

return Player 
