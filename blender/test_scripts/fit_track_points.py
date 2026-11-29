"""Sets up track-following cars so they stay on the points they ride on.

Run it from Blender's Text Editor with the scene open. A car is an Active rigid body with two
rigid body constraints to objects that follow a curve with Follow Path (the points). For each car:

1. Makes both bonds Hinges around the vertical, like a train car on two bogies: the car can turn
   left and right on each point as the track curves, but can't roll or pitch. Two Fixed bonds lock
   the car's angle to both points, which turn differently on a curve, so the car gets dragged off.
   Two Point bonds let it swing around the line between the points.
2. Parents each bond empty to its point, at the point's origin with no rotation, so the bond rides
   on the point and its hinge axis is the point's up axis. Moving the points or changing their
   offsets later can't leave a bond behind.
3. Turns on Fixed Position for both points, so their Offset Factor keys are used.
4. Re-keys the back point so it trails the front one by the same amount the whole way, since the
   car can't stretch. The front point (further along the curve at its first key) keeps its keys.

It also starts the rigid body cache on the scene's start frame.
"""
import bpy
from bpy_extras import anim_utils
from mathutils import Matrix


def follow_path(obj):
    return next((c for c in obj.constraints if c.type == "FOLLOW_PATH" and c.target), None)


def offset_curve(obj, con):
    # The Offset Factor's F-curve, or None if it isn't animated
    ad = obj.animation_data
    if not ad or not ad.action:
        return None
    bag = anim_utils.action_get_channelbag_for_slot(ad.action, ad.action_slot)
    fc = bag.fcurves.find(f'constraints["{con.name}"].offset_factor') if bag else None
    return fc if fc and fc.keyframe_points else None


def first_offset(obj, con):
    fc = offset_curve(obj, con)
    return fc.keyframe_points[0].co[1] if fc else con.offset_factor


def keep_spacing(front, back):
    # Re-keys the back point to trail the front one by the gap they start with, on the front point's
    # frames, so the two move at the same speed and never spread apart. Returns the gap
    front_con, back_con = follow_path(front), follow_path(back)
    gap = first_offset(front, front_con) - first_offset(back, back_con)
    front_fc = offset_curve(front, front_con)

    if front_fc is None:
        back_con.offset_factor = front_con.offset_factor - gap
        return gap

    back_fc = offset_curve(back, back_con)
    if back_fc is not None:
        back_fc.keyframe_points.clear()

    for key in front_fc.keyframe_points:
        back_con.offset_factor = key.co[1] - gap
        back_con.keyframe_insert("offset_factor", frame=key.co[0])

    for src, dst in zip(front_fc.keyframe_points, offset_curve(back, back_con).keyframe_points):
        dst.interpolation = src.interpolation
        dst.easing = src.easing

    return gap


def find_cars(scene):
    cars = {}

    for empty in scene.rigidbody_world.constraints.objects:
        rbc = empty.rigid_body_constraint
        if rbc is None or not rbc.object1 or not rbc.object2:
            continue

        for car, point in ((rbc.object1, rbc.object2), (rbc.object2, rbc.object1)):
            if car.rigid_body and car.rigid_body.type == "ACTIVE" and follow_path(point):
                cars.setdefault(car, []).append((empty, point))

    return cars


def main():
    scene = bpy.context.scene
    world = scene.rigidbody_world

    if world is None or world.constraints is None:
        print("No rigid body world with constraints in this scene")
        return

    world.point_cache.frame_start = scene.frame_start
    scene.frame_set(scene.frame_start)

    cars = find_cars(scene)
    if not cars:
        print("No cars found: need an Active rigid body bonded to objects that use Follow Path")
        return

    for car, bonds in cars.items():
        for empty, point in bonds:
            follow_path(point).use_fixed_location = True

            # On the point, at its origin, turning with it
            empty.parent = point
            empty.matrix_parent_inverse = Matrix.Identity(4)
            empty.location = (0, 0, 0)
            empty.rotation_euler = (0, 0, 0)

            empty.rigid_body_constraint.type = "HINGE"

        if len(bonds) == 2:
            (_, a), (_, b) = bonds
            # The point further along the track is the front one, and keeps its keys
            if first_offset(a, follow_path(a)) >= first_offset(b, follow_path(b)):
                front, back = a, b
            else:
                front, back = b, a
            gap = keep_spacing(front, back)
            print(f"{car.name}: {back.name} re-keyed to trail {front.name} by {gap:.4f} the whole way")

        print(f"{car.name}: {len(bonds)} bonds set to vertical hinges on "
              f"{', '.join(point.name for _, point in bonds)}")

    # Re-keying the points and re-parenting the bonds don't count as rigid body changes, so Blender
    # would keep playing frames it simulated before. Turning the world off and on clears them
    world.enabled = False
    world.enabled = True

    scene.frame_set(scene.frame_start)


main()
