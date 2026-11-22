"""Keyframe reduction: removes baked keyframes the curve can do without.

Baking the simulation keys every frame. Wherever a run of keys lies close enough to a straight line
from the first to the last, the keys in between are removed, since straight-line interpolation
between the two that are kept puts the object within the tolerance of where it was.
"""
import bpy
from bpy_extras import anim_utils
from mathutils import Matrix
import numpy as np


# The curves the Roblox export reads. Rotations come from rotation_euler, so objects using
# quaternions or axis-angle are left alone
REDUCED_PATHS = ("location", "rotation_euler")


def get_transform_curves(obj: bpy.types.Object) -> list[bpy.types.FCurve]:
    """The object's location and rotation_euler curves, or an empty list if it has none."""
    animation_data = obj.animation_data

    if obj.type != "MESH" or not animation_data or not animation_data.action:
        return []

    if obj.rotation_mode in ("QUATERNION", "AXIS_ANGLE"):
        return []

    channel_bag = anim_utils.action_get_channelbag_for_slot(animation_data.action, animation_data.action_slot)

    if not channel_bag:
        return []

    return [curve for curve in channel_bag.fcurves if curve.data_path in REDUCED_PATHS]


def find_held_tail(values: np.ndarray, tolerance: float) -> int:
    """The index of the earliest key that every key after it stays within tolerance of. A curve
    holds its last key's value after it, so all the keys after this one can go, the last included:
    the curve then holds this key's value to the end, which is close enough to all of them."""
    held = len(values) - 1
    tail_max = tail_min = values[held]

    # Walks back while the key and everything after it fits within tolerance of that key
    for index in range(len(values) - 2, -1, -1):
        value = values[index]
        tail_max = max(tail_max, value)
        tail_min = min(tail_min, value)

        if tail_max - value > tolerance or value - tail_min > tolerance:
            break

        held = index

    return held


def find_removable_keys(frames: np.ndarray, values: np.ndarray, tolerance: float) -> list[int]:
    """Indices of the keys that can go, keeping every value within tolerance of the curve that's left.

    First, the keys at the end where the value has settled are removed, the last one included, back
    to the key that the rest stay within tolerance of (see find_held_tail). Then, along the keys left,
    each key that's within tolerance of the line between the keys either side of it is removed:
    starting from a kept key, the line is stretched one key further at a time. While every key it
    passes over stays within tolerance, it keeps going. Once one doesn't, the keys inside the last
    line that fit are removed, and the next line starts from that line's end.
    """
    if len(frames) < 2:
        return []

    held = find_held_tail(values, tolerance)
    removable: list[int] = list(range(held + 1, len(frames)))

    # The straight-line pass only covers the keys up to the held one
    count = held + 1

    if count < 3:
        return removable

    start = 0
    start = 0
    end = 2

    while end < count:
        x0, y0 = frames[start], values[start]
        x1, y1 = frames[end], values[end]

        between = slice(start + 1, end)
        predicted = y0 + (y1 - y0) / (x1 - x0) * (frames[between] - x0)
        error = np.max(np.abs(predicted - values[between]))

        if error > tolerance:
            # The interior of the last line that fit, which ended one key back
            removable.extend(range(start + 1, end - 1))
            start = end - 1
            end = start + 2
        else:
            end += 1

    # The last line runs to the held key without going over
    removable.extend(range(start + 1, count - 1))

    return removable


def reduce_curve(curve: bpy.types.FCurve, tolerance: float) -> int:
    """Removes the keys the curve can do without and returns how many were removed."""
    points = curve.keyframe_points
    coords = np.zeros(len(points) * 2)
    points.foreach_get("co", coords)

    removable = find_removable_keys(coords[0::2], coords[1::2], tolerance)

    # From the end, so removing a key doesn't shift the indices of the ones still to go
    for index in sorted(removable, reverse=True):
        points.remove(points[index], fast=True)

    # fast=True skips recalculating the handles after each removal, so do it once here
    curve.update()

    return len(removable)


def changed_keys(values: np.ndarray) -> np.ndarray:
    """Which keys to keep: the first and last, and every key that differs from the ones either side
    of it. The same check Blender's own Bake to Keyframes makes, so a still stretch is two keys."""
    keep = np.ones(len(values), dtype=bool)

    if len(values) > 2:
        middle = values[1:-1]
        keep[1:-1] = np.abs(middle - values[:-2]) + np.abs(middle - values[2:]) >= 1e-4

    return keep


def write_curve(obj: bpy.types.Object, data_path: str, index: int, frames: np.ndarray, values: np.ndarray) -> int:
    """Replaces the keys on one of the object's curves with the given frames and values, all at once
    rather than a keyframe_insert per key. Returns how many keys were written."""
    action = obj.animation_data.action
    curve = action.fcurve_ensure_for_datablock(obj, data_path, index=index)

    keep = changed_keys(values)
    count = int(keep.sum())

    coords = np.empty(count * 2)
    coords[0::2] = frames[keep]
    coords[1::2] = values[keep]

    points = curve.keyframe_points
    points.clear()
    points.add(count)
    points.foreach_set("co", coords)

    # Sorts the keys and works out their handles, which foreach_set leaves alone
    curve.update()

    return count


def write_transform_keys(obj: bpy.types.Object, frames: list[int], matrices: list[Matrix]) -> int:
    """Keys the object's location and rotation on each frame from its world matrices, in the space
    of its own channels (relative to its parent, if it has one). Rotations are keyed in the object's
    rotation mode, each frame's Euler angles picked to follow on from the last so nothing flips.
    Returns how many keys were written."""
    if not obj.animation_data:
        obj.animation_data_create()

    if not obj.animation_data.action:
        obj.animation_data.action = bpy.data.actions.new(f"{obj.name}Action")

    parent_inverse = None
    if obj.parent:
        parent_inverse = (obj.parent.matrix_world @ obj.matrix_parent_inverse).inverted_safe()

    mode = obj.rotation_mode
    count = len(frames)
    locations = np.empty((count, 3))

    if mode == "QUATERNION":
        rotation_path, rotations = "rotation_quaternion", np.empty((count, 4))
    elif mode == "AXIS_ANGLE":
        rotation_path, rotations = "rotation_axis_angle", np.empty((count, 4))
    else:
        rotation_path, rotations = "rotation_euler", np.empty((count, 3))

    previous_euler = obj.rotation_euler.copy()
    previous_quaternion = None

    for i, world in enumerate(matrices):
        local = parent_inverse @ world if parent_inverse else world
        location, quaternion, _ = local.decompose()
        locations[i] = location

        if mode == "QUATERNION":
            # q and -q are the same rotation, so keep the sign that's closest to the last frame's
            if previous_quaternion is not None and quaternion.dot(previous_quaternion) < 0:
                quaternion.negate()
            previous_quaternion = quaternion
            rotations[i] = quaternion
        elif mode == "AXIS_ANGLE":
            axis, angle = quaternion.to_axis_angle()
            rotations[i] = (angle, *axis)
        else:
            previous_euler = quaternion.to_euler(mode, previous_euler)
            rotations[i] = previous_euler

    frame_array = np.asarray(frames, dtype=float)
    written = 0

    for axis in range(3):
        written += write_curve(obj, "location", axis, frame_array, locations[:, axis])

    for axis in range(rotations.shape[1]):
        written += write_curve(obj, rotation_path, axis, frame_array, rotations[:, axis])

    return written


def reduce_keyframes(objects: list[bpy.types.Object], tolerance: float) -> tuple[int, int]:
    """Reduces the location and rotation keys of every object and returns how many keys were
    removed out of how many there were."""
    removed = 0
    total = 0

    for obj in objects:
        for curve in get_transform_curves(obj):
            total += len(curve.keyframe_points)
            removed += reduce_curve(curve, tolerance)

    return removed, total
