import json
import math
# from export_keyframes import keyframes_to_json
import bpy
from bpy_extras import anim_utils
from mathutils import Euler, Vector

# Must match the multipliers in Roblox's KeyframeData
POSITION_SCALE = 10000
ROTATION_SCALE = 100000

def keyframe_channels(obj: bpy.types.Object) -> list[bpy.types.FCurve]:
    """The object's location and rotation_euler curves, or an empty list if it has none."""
    animation_data = obj.animation_data
    if obj.type != 'MESH' or not animation_data or not animation_data.action:
        return []

    # Rotations are read from rotation_euler, which quaternion and axis-angle objects don't use
    if obj.rotation_mode in ('QUATERNION', 'AXIS_ANGLE'):
        return []

    channel_bag = anim_utils.action_get_channelbag_for_slot(animation_data.action, animation_data.action_slot)
    if not channel_bag:
        return []

    return [f for f in channel_bag.fcurves if f.data_path in ("location", "rotation_euler")]


def has_keyframes(scene: bpy.types.Scene) -> bool:
    return any(keyframe_channels(obj) for obj in scene.objects)


def collect_keyframes(scene: bpy.types.Scene) -> dict:
    """
    Store keyframe data as:
    {
        fps: number,
        collection: string # The top-level collections the objects are in, comma separated
        count: number # How many objects there are
        objects: { string } # An array of required object names
        frames: {
            # Create a map of frames
            dict[frame] = {
                # Every object keyed on that frame
                map[obj] = [px, py, pz, qx, qy, qz]
            }
        }
    }
    """

    data = {}
    names = {}
    collections = set()

    # Report each mesh's top-level collection, not the part collection it sits in, so nesting
    # never reaches the export. RigidBodyWorld isn't a child of the scene collection, so it's skipped
    top_level = list(scene.collection.children)

    depsgraph = bpy.context.evaluated_depsgraph_get()

    # Every animated mesh in the scene, so the export doesn't depend on what's selected
    for obj in scene.objects:
        f_curves = keyframe_channels(obj)

        if not names.get(obj.name) and obj.type == 'MESH' and any(keyframe_channels(obj)):
            names[obj.name] = len(names) + 1
            collections.update(c for c in top_level if obj.name in c.all_objects)

        if not f_curves:
            continue

        frames = sorted({math.floor(point.co[0]) for f_curve in f_curves for point in f_curve.keyframe_points})

        # Built per object first, then merged into data under each frame. Channels without a
        # curve keep the object's current value, since nothing animates them.
        obj_data = {frame: [*obj.location, *obj.rotation_euler] for frame in frames}

        for f_curve in f_curves:
            offset = 0 if f_curve.data_path == "location" else 3
            for frame in frames:
                obj_data[frame][f_curve.array_index + offset] = f_curve.evaluate(frame)

        # Roblox places a MeshPart at the centre of its mesh's bounding box, not at the Blender
        # object's origin (which Fracture puts at the centre of mass, for the physics). So the
        # position sent is where that centre is on each frame: the origin plus the centre's offset
        # from it, turned with the object. Pieces whose origin is already at the centre get no offset
        # From the evaluated object, so the bounds are current and include modifiers, like the mesh
        # Roblox gets
        bounds = obj.evaluated_get(depsgraph).bound_box
        center = sum((Vector(corner) for corner in bounds), Vector()) / 8
        center_offset = Vector((center.x * obj.scale.x, center.y * obj.scale.y, center.z * obj.scale.z))

        # Convert Euler angles to quaternions:
        for frame in frames:
            euler = Euler(obj_data[frame][3:6], obj.rotation_mode)
            obj_data[frame][0:3] = Vector(obj_data[frame][0:3]) + euler.to_matrix() @ center_offset

            quaternion = euler.to_quaternion()
            w_sign = math.copysign(1, quaternion[0])
            # Drop the quaternion's w component, we can rebuild it on the other side of the pipeline
            # with w = math.sqrt(math.max(0, 1 - x*x - y*y - z*z))
            obj_data[frame][3:6] = [round(x * ROTATION_SCALE * w_sign) for x in quaternion[1:4]]
            obj_data[frame][0:3] = [round(x * POSITION_SCALE) for x in obj_data[frame][0:3]]

            data.setdefault(frame, {})[names.get(obj.name)] = obj_data[frame]

    # Roblox keyframes are timed in seconds, so it needs the frame rate to convert
    render = scene.render

    # The range that was baked, chosen the same way as the bake: the preview range when it's on.
    # Keyframe reduction removes settled keys at the end of each curve, so frames with no keys at
    # all can't be told apart from frames that weren't baked without it
    if scene.use_preview_range:
        frame_start, frame_end = scene.frame_preview_start, scene.frame_preview_end
    else:
        frame_start, frame_end = scene.frame_start, scene.frame_end

    return {
        "fps": render.fps / render.fps_base,
        "frameStart": frame_start,
        "frameEnd": frame_end,
        "collection": ", ".join(sorted(c.name for c in collections)),
        # The number of keyframed meshes, since objects is keyed by index and Roblox's # can't count it
        "count": len(names),
        "objects": {v: k for k, v in names.items()},
        # Objects can have different keyframes, so put the frames back in order
        "frames": dict(sorted(data.items())),
    }


def keyframes_to_json(scene: bpy.types.Scene) -> str:
    return json.dumps(collect_keyframes(scene), separators=(",", ":"))
