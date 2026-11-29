"""Adds the two track points for each train car, and bonds the car to them.

How to use: in Object Mode, select the cars, then Shift-click the track curve last so it's the
active object. Run this from Blender's Text Editor. Settings are just below.

For each selected car it:
1. Finds where the car is along the track on the start frame.
2. Adds two points (small passive, Animated rigid bodies) on the track, ahead of and behind that spot,
   POINT_SPACING of the car's length apart. Each follows the track with Follow Path (Fixed
   Position, Follow Curve) and is keyed to travel TRAVEL along it between START_FRAME and
   END_FRAME. Both are keyed the same way, so they never spread apart.
3. Turns the car to face along the track and centres it over the two points, keeping its height.
4. Bonds the car to each point with a vertical hinge, parented to the point, so the car can turn on
   the points as the track curves but can't roll or pitch.

Running it again removes the points and bonds it made for those cars before, and any other bonds
the car has, then makes new ones.
"""
import math

import bpy
from bpy_extras import anim_utils
from mathutils import Matrix, Vector

# ---- Settings ----
START_FRAME = None       # None uses the scene's start frame
END_FRAME = None         # None uses the scene's end frame
TRAVEL = 1.0             # how far along the track the car goes, as a fraction of the track's length
POINT_SPACING = 0.65     # distance between a car's two points, as a fraction of the car's length
USE_BREAKING = False     # whether the car can break off its points
BREAK_THRESHOLD = 1000.0
# Solver iterations for each bond. Blender's default lets the bonds stretch at speed, so cars swing
# up to about 6 m off the track on curves. 200 holds them to the track; more doesn't help further
BOND_ITERATIONS = 200
SAMPLES = 1000           # positions sampled along the track to find where each car is
# Offset Factors searched for each car. Follow Path carries on in a straight line past either end
# of the track, so a car sitting before its start gets a negative factor
SEARCH_FROM, SEARCH_TO = -0.5, 1.5

TAG = "kf_track_car"     # set on the points and bonds this script makes, holding the car's name


def track_samples(curve, depsgraph_update):
    """World positions along the track for evenly spaced Offset Factors, measured the same way
    Follow Path places objects, so a car's spot maps straight back to an Offset Factor."""
    probe = bpy.data.objects.new("kf_track_probe", None)
    bpy.context.scene.collection.objects.link(probe)
    con = probe.constraints.new("FOLLOW_PATH")
    con.target = curve
    con.use_fixed_location = True

    positions = []
    try:
        for i in range(SAMPLES + 1):
            con.offset_factor = sample_factor(i)
            depsgraph_update()
            positions.append(probe.matrix_world.translation.copy())
    finally:
        bpy.data.objects.remove(probe)

    return positions


def sample_factor(i):
    return SEARCH_FROM + (SEARCH_TO - SEARCH_FROM) * i / SAMPLES


def nearest_factor(samples, location):
    # Nearest by ground distance, since the car sits above the track
    best = min(range(len(samples)), key=lambda i: (samples[i].xy - location.xy).length_squared)
    return sample_factor(best), best


def long_axis(obj):
    # The car's longest side, as an axis index (0 = X, 1 = Y, 2 = Z) in its own space
    size = [abs(v) for v in obj.dimensions]
    return max(range(3), key=lambda i: size[i])


def remove_old(car, world):
    old = [o for o in bpy.data.objects if o.get(TAG) == car.name]

    for empty in list(world.constraints.objects):
        rbc = empty.rigid_body_constraint
        if rbc and car in (rbc.object1, rbc.object2) and empty.type == "EMPTY" and empty not in old:
            old.append(empty)

    meshes = [o.data for o in old if o.type == "MESH"]
    bpy.data.batch_remove(old)
    for mesh in meshes:
        if mesh.users == 0:
            bpy.data.meshes.remove(mesh)


def add_point(name, car, curve, width, collection):
    mesh = bpy.data.meshes.new(name)
    half_w, half_h = width / 2, max(width * 0.04, 0.05)
    verts = [Vector((x, y, z)) for x in (-half_w, half_w) for y in (-half_w, half_w) for z in (-half_h, half_h)]
    faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
    mesh.from_pydata(verts, [], faces)
    mesh.update()

    point = bpy.data.objects.new(name, mesh)
    point[TAG] = car.name
    collection.objects.link(point)

    con = point.constraints.new("FOLLOW_PATH")
    con.target = curve
    con.use_fixed_location = True
    con.use_curve_follow = True
    con.forward_axis = "FORWARD_Y"
    con.up_axis = "UP_Z"
    return point, con


def key_offset(point, con, start_factor, start, end):
    con.offset_factor = start_factor
    con.keyframe_insert("offset_factor", frame=start)
    con.offset_factor = start_factor + TRAVEL
    con.keyframe_insert("offset_factor", frame=end)

    ad = point.animation_data
    bag = anim_utils.action_get_channelbag_for_slot(ad.action, ad.action_slot)
    for key in bag.fcurves.find(f'constraints["{con.name}"].offset_factor').keyframe_points:
        key.interpolation = "LINEAR"


def add_bond(car, point, world, collection):
    empty = bpy.data.objects.new(f"Constraint_{point.name}", None)
    empty[TAG] = car.name
    empty.empty_display_size = 0.1
    collection.objects.link(empty)

    # On the point, turning with it, so the hinge axis is the point's up axis
    empty.parent = point
    empty.matrix_parent_inverse = Matrix.Identity(4)

    world.constraints.objects.link(empty)
    rbc = empty.rigid_body_constraint
    rbc.type = "HINGE"
    rbc.object1 = car
    rbc.object2 = point
    rbc.disable_collisions = True
    rbc.use_breaking = USE_BREAKING
    rbc.breaking_threshold = BREAK_THRESHOLD
    rbc.use_override_solver_iterations = True
    rbc.solver_iterations = BOND_ITERATIONS


def main():
    context = bpy.context
    scene = context.scene
    curve = context.active_object
    cars = [o for o in context.selected_objects if o.type == "MESH" and o is not curve]

    if curve is None or curve.type != "CURVE":
        print("Select the cars, then the track curve last so it's active")
        return
    if not cars:
        print("No cars selected")
        return

    start = scene.frame_start if START_FRAME is None else START_FRAME
    end = scene.frame_end if END_FRAME is None else END_FRAME
    scene.frame_set(start)

    if scene.rigidbody_world is None:
        bpy.ops.rigidbody.world_add()
    world = scene.rigidbody_world
    if world.collection is None:
        world.collection = bpy.data.collections.new("RigidBodyWorld")
    if world.constraints is None:
        world.constraints = bpy.data.collections.new("RigidBodyConstraints")

    length = curve.data.splines[0].calc_length() * max(curve.matrix_world.to_scale())
    samples = track_samples(curve, context.view_layer.update)

    for car in cars:
        remove_old(car, world)

        if car.rigid_body is None:
            with context.temp_override(object=car, active_object=car, selected_objects=[car]):
                bpy.ops.rigidbody.object_add(type="ACTIVE")
        car.rigid_body.type = "ACTIVE"
        car.rigid_body.kinematic = False

        axis = long_axis(car)
        car_length = car.dimensions[axis]
        car_width = min(d for i, d in enumerate(car.dimensions) if i != 2 and i != axis) if axis != 2 else car.dimensions[0]
        half_gap = POINT_SPACING * car_length / 2 / length

        center = car.matrix_world @ (sum((Vector(c) for c in car.bound_box), Vector()) / 8)
        mid_factor, index = nearest_factor(samples, center)
        front_factor, back_factor = mid_factor + half_gap, mid_factor - half_gap

        collection = car.users_collection[0]
        front, front_con = add_point(f"{car.name}_point_front", car, curve, car_width, collection)
        back, back_con = add_point(f"{car.name}_point_back", car, curve, car_width, collection)
        key_offset(front, front_con, front_factor, start, end)
        key_offset(back, back_con, back_factor, start, end)

        context.view_layer.update()
        a, b = front.matrix_world.translation, back.matrix_world.translation

        # Face the car along the track, keeping whichever way round it already was
        car_dir = (car.matrix_world.to_3x3() @ Vector([1 if i == axis else 0 for i in range(3)])).xy
        track_dir = (a - b).xy
        if car_dir.length > 1e-6 and track_dir.length > 1e-6:
            turn = car_dir.angle_signed(track_dir)
            if abs(turn) > math.pi / 2:
                turn -= math.copysign(math.pi, turn)
            location = car.matrix_world.translation.copy()
            car.matrix_world = Matrix.Translation(location) @ Matrix.Rotation(-turn, 4, "Z") @ Matrix.Translation(-location) @ car.matrix_world

        # Centre it over the points, keeping its height
        context.view_layer.update()
        center = car.matrix_world @ (sum((Vector(c) for c in car.bound_box), Vector()) / 8)
        mid = (a + b) / 2
        car.matrix_world = Matrix.Translation(Vector((mid.x - center.x, mid.y - center.y, 0))) @ car.matrix_world

        for point in (front, back):
            with context.temp_override(object=point, active_object=point, selected_objects=[point]):
                bpy.ops.rigidbody.object_add(type="PASSIVE")
            point.rigid_body.kinematic = True
            point.rigid_body.collision_shape = "BOX"
            add_bond(car, point, world, collection)

        print(f"{car.name}: points at {back_factor:.4f} and {front_factor:.4f} of the track, "
              f"{POINT_SPACING * car_length:.2f} m apart, travelling {TRAVEL:.2f} by frame {end}")

    world.point_cache.frame_start = start
    # Clears frames simulated before, which otherwise keep playing
    world.enabled = False
    world.enabled = True
    scene.frame_set(start)


main()
