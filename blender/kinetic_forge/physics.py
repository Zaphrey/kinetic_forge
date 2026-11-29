import random
from typing import Literal, NamedTuple, TypedDict

import bmesh
import bpy
from bpy.types import Object
import mathutils
import numpy as np
from mathutils import bvhtree, Matrix, Vector

TOUCH_TOLERANCE = 0.01

# Fractured pieces fit together with no gap, and Cell Fracture's cells even overlap their
# neighbours slightly (up to about 0.9 mm on a 2 m cube). Overlapping hulls collide from the first
# frame, and their bonds get collisions turned off, so the pieces pass through each other once they
# break. So Apply gives each piece a Displace modifier that pulls its surface in by this much,
# which has to cover that overlap with both pieces' insets together. Bullet builds hulls from the
# mesh after deform modifiers, so only the simulated shape shrinks, and the mesh itself stays
# exact for editing and exporting. Baking removes the modifier
COLLISION_INSET = 0.001
INSET_MODIFIER = "KF Collision Inset"
# Pieces are never pulled in by more than this fraction of their thinnest side, so thin ones
# don't turn inside out
MAX_INSET_FRACTION = 0.1

# Points sampled along each edge, besides its ends, when looking for where two pieces touch
EDGE_SAMPLES = 7

# Tilted off the axes so a ray is unlikely to run exactly along an edge or face
INSIDE_RAY_DIRECTIONS = (
    Vector((0.577, 0.577, 0.577)).normalized(),
    Vector((-0.71, 0.21, 0.67)).normalized(),
    Vector((0.13, -0.88, -0.45)).normalized(),
)

ConstraintType = Literal[
    "FIXED", "POINT", "HINGE", "SLIDER", "PISTON", "GENERIC", "GENERIC_SPRING", "MOTOR"
]

class AABB(TypedDict):
    min: np.ndarray
    max: np.ndarray


class Contact(NamedTuple):
    point: Vector
    normal: Vector     # points from piece A toward piece B
    long_axis: Vector  # longest direction of the shared face, perpendicular to normal
    area: float
    distance: float
    overlapping: bool = False  # the pieces cut into each other instead of meeting face to face


def solve_loads(contacts):
    """
    contacts:  {(a, b): Contact} where a and b are in `objects`
    returns:   (loads, unsupported)
               loads       {frozenset((a, b)): load on that bond}
               unsupported [objects with no path of bonds to an anchor]
    """
    objects = list({o for pair in contacts for o in pair})
    anchored = {o for o in objects
        if o.rigid_body is None or o.rigid_body.type == 'PASSIVE'}

    # Nothing holds the structure up, so assume it's resting on the ground on its lowest pieces
    if not anchored:
        anchored = find_ground_pieces(objects)

    gravity = bpy.context.scene.gravity.length
    idx = {o: k for k, o in enumerate(objects)}
    n = len(objects)

    # stiffness matrix C and weights w
    C = np.zeros((n, n))
    for (a, b), ct in contacts.items():
        if ct[3] <= 1e-12 or ct[4] <= 1e-9:
            continue                                   # degenerate contact
        i, j = idx[a], idx[b]
        C[i, j] = C[j, i] = ct[3] / ct[4]

    anch = np.array([o in anchored for o in objects])
    w = np.array([0.0 if o in anchored else o.rigid_body.mass * gravity
                  for o in objects])

    # flood fill: which objects have a path of bonds to an anchor?
    supported = anch.copy()
    stack = list(np.flatnonzero(anch))
    while stack:
        i = stack.pop()
        for j in np.flatnonzero(C[i] > 0):
            if not supported[j]:
                supported[j] = True
                stack.append(j)

    # weighted graph Laplacian, solved for the supported, non-anchored objects
    K = np.diag(C.sum(axis=1)) - C
    free = np.flatnonzero(supported & ~anch)
    u = np.zeros(n)                                    # anchors stay at 0
    if len(free):
        u[free] = np.linalg.solve(K[np.ix_(free, free)], w[free])

    # load on each bond
    loads = {}
    for (a, b) in contacts:
        i, j = idx[a], idx[b]
        if C[i, j] > 0 and supported[i] and supported[j]:
            loads[frozenset((a, b))] = abs(C[i, j] * (u[i] - u[j]))

    unsupported = [objects[i] for i in range(n) if not supported[i]]
    return loads, unsupported


def find_ground_pieces(objects: list[Object], tolerance: float = TOUCH_TOLERANCE) -> set[Object]:
    # The lowest point of each object, from its world-space bounding box
    lowest = {
        o: min((o.matrix_world @ Vector(corner)).z for corner in o.bound_box)
        for o in objects
    }

    if not lowest:
        return set()

    ground = min(lowest.values())
    return {o for o, z in lowest.items() if z - ground <= tolerance}


def get_break_thresholds(contacts: dict[tuple[Object, Object], Contact], loads: dict[frozenset, float], strength_per_area: float, load_factor: float = 1.2, minimum: float = 0) -> dict[frozenset, float]:
    # Every bond gets a base strength from its contact area, so bigger shared faces hold better.
    # Bonds that carry the structure's weight get that load on top, times a safety factor.
    # Small contacts would otherwise come out so weak they break almost instantly, hence the minimum
    return {
        (key := frozenset(pair)): max(minimum, contact.area * strength_per_area + loads.get(key, 0) * load_factor)
        for pair, contact in contacts.items()
    }

def get_physics_step(scene: bpy.types.Scene) -> float:
    # Seconds of simulated time per physics substep. Bullet compares a constraint's breaking
    # threshold against the impulse applied in one substep, so a force has to be multiplied by this
    world = scene.rigidbody_world
    fps = scene.render.fps / scene.render.fps_base
    return world.time_scale / (fps * world.substeps_per_frame)


def get_constraint_thresholds(scene: bpy.types.Scene) -> dict[frozenset, float]:
    # The breaking threshold actually set on each bond. Bonds that can't break are left out
    world = scene.rigidbody_world

    if world is None or world.constraints is None:
        return {}

    return {
        frozenset((rbc.object1, rbc.object2)): rbc.breaking_threshold
        for empty in world.constraints.objects
        if (rbc := empty.rigid_body_constraint) is not None
        and rbc.enabled and rbc.use_breaking
        and rbc.object1 is not None and rbc.object2 is not None
    }


def get_piece_stress(loads: dict[frozenset, float], thresholds: dict[frozenset, float], step: float) -> dict[Object, float]:
    # Utilization of a bond: the impulse its resting load applies each substep, over the impulse
    # it breaks at. At 1 or more, gravity alone is enough to break it.
    # A piece is only as strong as its most strained bond, so each piece takes the max.
    stress: dict[Object, float] = {}

    for key, threshold in thresholds.items():
        utilization = loads.get(key, 0) * step / max(threshold, 1e-12)

        for obj in key:
            stress[obj] = max(stress.get(obj, 0), utilization)

    return stress


def get_world_aabb(verts: np.ndarray) -> AABB:
    return {"min": verts.min(axis=0), "max": verts.max(axis=0)}


def get_triangles(obj: bpy.types.Object) -> np.ndarray:
    # (n, 3) vertex indices, one row per triangle
    mesh = obj.data
    mesh.calc_loop_triangles()

    tris = np.empty(len(mesh.loop_triangles) * 3, dtype=np.int32)
    mesh.loop_triangles.foreach_get("vertices", tris)
    return tris.reshape(-1, 3)


def get_hull(verts: np.ndarray, tris: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    # The piece's convex hull as (verts, tris). Bullet collides Convex Hull pieces using this, not
    # the mesh, so a concave piece's hull covers its gaps and can overlap pieces its mesh doesn't.
    # Falls back to the mesh when the points are flat and have no hull
    bm = bmesh.new()

    try:
        for co in verts.tolist():
            bm.verts.new(co)

        result = bmesh.ops.convex_hull(bm, input=bm.verts[:])

        # Points inside the hull are left loose, so drop them
        leftover = {g for g in result["geom_interior"] + result["geom_unused"] if isinstance(g, bmesh.types.BMVert)}
        bmesh.ops.delete(bm, geom=list(leftover), context="VERTS")
        bmesh.ops.triangulate(bm, faces=bm.faces[:])

        if not bm.faces:
            return verts, tris

        bm.verts.index_update()
        hull_verts = np.array([v.co[:] for v in bm.verts], dtype=np.float64)
        hull_tris = np.array([[v.index for v in f.verts] for f in bm.faces], dtype=np.int32)
    finally:
        bm.free()

    return hull_verts, hull_tris


def get_bvh(obj: bpy.types.Object, verts: np.ndarray, tris: np.ndarray | None = None) -> bvhtree.BVHTree:
    if tris is None:
        tris = get_triangles(obj)

    return bvhtree.BVHTree.FromPolygons(verts.tolist(), tris.tolist(), all_triangles=True)


def get_world_verts(obj: bpy.types.Object) -> np.ndarray:
    mesh = obj.data
    co = np.empty(len(mesh.vertices) * 3, dtype=np.float32)
    mesh.vertices.foreach_get("co", co)
    co = co.reshape(-1, 3)

    # Contacts are measured on the shape Bullet collides, so the collision inset is moved in the
    # same way the modifier does it: along each vertex normal, by strength times (1 - midlevel)
    inset = obj.modifiers.get(INSET_MODIFIER)
    if inset is not None and inset.show_viewport:
        normals = np.empty(len(mesh.vertices) * 3, dtype=np.float32)
        mesh.vertex_normals.foreach_get("vector", normals)
        co = co + normals.reshape(-1, 3) * (inset.strength * (1 - inset.mid_level))

    matrix = np.array(obj.matrix_world)
    return co @ matrix[:3, :3].T + matrix[:3, 3]


def surface_samples(verts: np.ndarray, tris: np.ndarray | None) -> np.ndarray:
    # A piece's corners plus points along its edges. Corners alone miss faces that overlap like a
    # plus sign, where no corner of either lies on the other, but their edges cross each other's
    # face. Triangle edges include diagonals across faces, which are still on the surface
    if tris is None or not len(tris):
        return verts

    edges = np.concatenate((tris[:, [0, 1]], tris[:, [1, 2]], tris[:, [2, 0]]))
    edges = np.unique(np.sort(edges, axis=1), axis=0)

    t = np.linspace(0, 1, EDGE_SAMPLES + 2)[1:-1]
    start, end = verts[edges[:, 0]], verts[edges[:, 1]]
    along = start[:, None, :] + (end - start)[:, None, :] * t[None, :, None]

    return np.concatenate((verts, along.reshape(-1, 3)))


def touching_points(
    tree: bvhtree.BVHTree,
    aabb: AABB,
    other_verts: np.ndarray,
    tolerance: float,
    other_tris: np.ndarray | None = None,
) -> tuple[list[Vector], Vector]:
    # The other piece's surface points that lie on this piece: halfway across the gap to it, plus
    # the sum of this piece's surface normals there
    samples = surface_samples(other_verts, other_tris)
    inside = np.all((samples >= aabb["min"] - tolerance) & (samples <= aabb["max"] + tolerance), axis=1)

    midpoints = []
    normal_sum = Vector()

    for co in samples[inside].tolist():
        location, normal, _index, _distance = tree.find_nearest(co, tolerance)

        if location is not None:
            midpoints.append((Vector(co) + location) / 2)
            normal_sum += normal

    return midpoints, normal_sum


def find_contact(
    tree_a: bvhtree.BVHTree,
    aabb_a: AABB,
    verts_a: np.ndarray,
    verts_b: np.ndarray,
    tolerance: float = TOUCH_TOLERANCE,
    tree_b: bvhtree.BVHTree | None = None,
    aabb_b: AABB | None = None,
    tris_a: np.ndarray | None = None,
    tris_b: np.ndarray | None = None,
) -> Contact | None:
    # With the triangles, points along the edges are checked too, not just the corners
    midpoints, normal_sum = touching_points(tree_a, aabb_a, verts_b, tolerance, tris_b)

    # With B's tree as well, A's points lying on B count too. When the two faces only partly
    # overlap (one overhangs the other), each side alone may only have a couple of points on
    # the other, which is a line, not an area. B's normals point back towards A, so they're
    # subtracted
    if tree_b is not None and aabb_b is not None:
        back, back_normals = touching_points(tree_b, aabb_b, verts_a, tolerance, tris_a)
        midpoints += back
        normal_sum -= back_normals

    if not midpoints:
        return None

    point = sum(midpoints, Vector()) / len(midpoints)

    # The contact sits on A's surface, so the direction out from A's center points toward B
    center_a = Vector((aabb_a["min"] + aabb_a["max"]) / 2)
    toward_b = point - center_a

    # Only used when the contact points don't define a plane. Opposing hit normals
    # (e.g. pieces meeting only at a corner) can cancel out, hence the further fallbacks
    fallback_normal = next(
        (v.normalized() for v in (normal_sum, toward_b) if v.length > 1e-6),
        Vector((0, 0, 1)),
    )

    return contact_from_points(midpoints, point, fallback_normal, toward_b, verts_a, verts_b)


def find_overlap_contact(
    tree_a: bvhtree.BVHTree,
    tris_a: np.ndarray,
    verts_a: np.ndarray,
    tree_b: bvhtree.BVHTree,
    tris_b: np.ndarray,
    verts_b: np.ndarray,
) -> Contact | None:
    # For pieces that cut into each other, e.g. where a beam runs into a post. find_contact misses
    # these, since most of B's corners sit deeper inside A than the touch tolerance.
    # The triangles where the two surfaces cross outline the overlap, so the contact is built from them
    pairs = tree_a.overlap(tree_b)

    if not pairs:
        return None

    crossing_a = np.unique([a for a, _b in pairs])
    crossing_b = np.unique([b for _a, b in pairs])

    centroids = np.concatenate((
        verts_a[tris_a[crossing_a]].mean(axis=1),
        verts_b[tris_b[crossing_b]].mean(axis=1),
    ))
    midpoints = [Vector(c) for c in centroids]
    point = sum(midpoints, Vector()) / len(midpoints)

    # The overlap can sit anywhere relative to A's center, so point the normal from A to B instead
    toward_b = Vector(verts_b.mean(axis=0) - verts_a.mean(axis=0))
    fallback_normal = toward_b.normalized() if toward_b.length > 1e-6 else Vector((0, 0, 1))

    contact = contact_from_points(midpoints, point, fallback_normal, toward_b, verts_a, verts_b)
    return contact._replace(overlapping=True) if contact else None


def count_crossings(tree: bvhtree.BVHTree, point: Vector, direction: Vector, limit: int = 64) -> int:
    crossings = 0
    origin = point

    while crossings < limit:
        location, _normal, _index, _distance = tree.ray_cast(origin, direction)

        if location is None:
            break

        crossings += 1
        # Start the next ray just past this hit, so it isn't counted again
        origin = location + direction * 1e-5

    return crossings


def point_inside(tree: bvhtree.BVHTree, point: Vector) -> bool:
    # A ray from a point inside a closed mesh crosses its surface an odd number of times. Works
    # for concave pieces and doesn't depend on which way the face normals point. Several rays
    # vote, in case one skims an edge and counts a crossing twice
    inside_votes = sum(count_crossings(tree, point, d) % 2 == 1 for d in INSIDE_RAY_DIRECTIONS)
    return inside_votes * 2 > len(INSIDE_RAY_DIRECTIONS)


def find_contained_contact(
    tree_a: bvhtree.BVHTree,
    verts_a: np.ndarray,
    tree_b: bvhtree.BVHTree,
    verts_b: np.ndarray,
) -> Contact | None:
    # One piece sitting completely inside the other, e.g. a short post piece buried in a slab.
    # Their surfaces never cross, so find_overlap_contact can't see it
    center_a = Vector(verts_a.mean(axis=0))
    center_b = Vector(verts_b.mean(axis=0))

    if point_inside(tree_a, center_b):
        inner = verts_b
    elif point_inside(tree_b, center_a):
        inner = verts_a
    else:
        return None

    # Bond at the buried piece's center. Its size stands in for the contact area, and the
    # distance between centers keeps the load solver's stiffness (area / distance) finite
    toward_b = center_b - center_a
    normal = toward_b.normalized() if toward_b.length > 1e-6 else Vector((0, 0, 1))
    extent = inner.max(axis=0) - inner.min(axis=0)
    area = float(np.sort(extent)[1:].prod())  # the two largest sides

    return Contact(
        point=Vector(inner.mean(axis=0)),
        normal=normal,
        long_axis=normal.orthogonal().normalized(),
        area=area,
        distance=max(toward_b.length, 1e-3),
        overlapping=True,
    )


def contact_from_points(
    midpoints: list[Vector],
    point: Vector,
    fallback_normal: Vector,
    toward_b: Vector,
    verts_a: np.ndarray,
    verts_b: np.ndarray,
) -> Contact | None:
    normal, long_axis = contact_axes(midpoints, point, fallback_normal)

    if normal.dot(toward_b) < 0:
        normal = -normal

    u = long_axis
    v = normal.cross(long_axis)

    projected_points = [((d := m - point).dot(u), d.dot(v)) for m in midpoints]
    hull = mathutils.geometry.convex_hull_2d(projected_points)
    outline = np.array(projected_points)[hull]

    x, y = outline[:, 0], outline[:, 1]
    x1, y1 = np.roll(x, -1), np.roll(y, -1)
    cr = x * y1 - x1 * y
    signed_area = 0.5 * cr.sum()
    area = float(abs(signed_area))                         # same as your area

    c_i = verts_a.mean(axis=0)
    c_j = verts_b.mean(axis=0)

    if area <= 1e-12:         
        return None
    
     # skip degenerate contacts
    cx = float(((x + x1) * cr).sum() / (6 * signed_area))
    cy = float(((y + y1) * cr).sum() / (6 * signed_area))
    p = point + cx * u + cy * v                        # centroid, back in 3D
    n = u.cross(v).normalized()                        # interface normal

    d_ij = float(abs((c_i - p).dot(n)) + abs((c_j - p).dot(n)))

    return Contact(point, normal, long_axis, area, d_ij)


def contact_axes(midpoints: list[Vector], center: Vector, fallback_normal: Vector) -> tuple[Vector, Vector]:
    # Returns (normal, long_axis). Contact points are the shared face's corners, where
    # find_nearest can report a side face's normal, so fit the face's plane to the points instead
    if len(midpoints) >= 3:
        offsets = np.array(midpoints) - np.array(center)
        values, vectors = np.linalg.eigh(offsets.T @ offsets)  # ascending: least spread first

        # The least-spread direction is the face's normal, the most-spread is its long axis.
        # Points along a single line (middle value ~0) don't define a plane, though
        if values[1] > 1e-6 * values[2]:
            return Vector(vectors[:, 0]).normalized(), Vector(vectors[:, 2]).normalized()

        long_axis = Vector(vectors[:, 2])
    elif len(midpoints) == 2:
        long_axis = midpoints[1] - midpoints[0]
    else:
        long_axis = fallback_normal.orthogonal()

    # Remove any part along the normal so the two axes are exactly perpendicular
    long_axis -= fallback_normal * long_axis.dot(fallback_normal)

    if long_axis.length < 1e-6:
        long_axis = fallback_normal.orthogonal()

    return fallback_normal, long_axis.normalized()


def constraint_rotation(type: ConstraintType, normal: Vector, long_axis: Vector) -> Matrix:
    match type:
        case "HINGE":
            # Rotates around local Z, so Z runs along the shared face
            x, y, z = normal, long_axis.cross(normal), long_axis
        case "SLIDER":
            # Slides along local X, so X runs along the shared face
            x, y, z = long_axis, normal, long_axis.cross(normal)
        case "PISTON" | "GENERIC" | "GENERIC_SPRING":
            # X pulls the pieces apart; Y and Z slide them along the face
            x, y, z = normal, long_axis, normal.cross(long_axis)
        case _:
            # Fixed and Point don't use the orientation
            return Matrix.Identity(3)

    # Matrix() takes rows, but each axis has to be a column
    return Matrix((x, y, z)).transposed()


def remove_ghost_bodies(scene: bpy.types.Scene) -> int:
    # Takes rigid bodies and constraints that are no longer in the scene out of its simulation.
    # Removing a fracture's collection without deleting its pieces leaves them like this: invisible,
    # but still in the rigid body world, so Bullet keeps simulating them where they were, and
    # every new fracture in the same place gets thrown out of them. They're only unlinked, not
    # deleted, in case another scene still uses them. Returns how many were taken out
    world = scene.rigidbody_world

    if world is None:
        return 0

    in_scene = set(scene.objects)
    removed = 0

    for collection in (world.collection, world.constraints):
        if collection is None:
            continue

        ghosts = [obj for obj in collection.objects if obj not in in_scene]
        for obj in ghosts:
            collection.objects.unlink(obj)
        removed += len(ghosts)

    return removed


def remove_constraints_between(pieces: list[bpy.types.Object]) -> None:
    rigidbody_world = bpy.context.scene.rigidbody_world

    if rigidbody_world is None or rigidbody_world.constraints is None:
        return

    names = {piece.name for piece in pieces}

    stale_empties = []

    for obj in list(rigidbody_world.constraints.objects):
        rbc = obj.rigid_body_constraint

        # Also constraints left pointing at nothing, from pieces deleted by an earlier fracture
        is_stale = (
            rbc is None
            or rbc.object1 is None or rbc.object2 is None
            or (rbc.object1.name in names and rbc.object2.name in names)
        )

        if not is_stale:
            continue

        # Only delete the bond empties. A mesh can land in the constraints collection too (linked
        # into it, or carrying a constraint of its own), and deleting it would destroy a piece, so
        # just take it out of the constraint world instead
        if obj.type == 'EMPTY' and obj.name not in names:
            stale_empties.append(obj)
        else:
            rigidbody_world.constraints.objects.unlink(obj)

    # One batch removal is much faster than removing empties one by one
    bpy.data.batch_remove(stale_empties)


def get_touching_pieces(pieces: list[bpy.types.Object]) -> list[tuple[Object, Object, Contact]]:
    piece_verts = {piece: get_world_verts(piece) for piece in pieces}
    piece_aabbs = {piece: get_world_aabb(piece_verts[piece]) for piece in pieces}
    piece_tris = {piece: get_triangles(piece) for piece in pieces}
    piece_bvh_trees = {piece: get_bvh(piece, piece_verts[piece], piece_tris[piece]) for piece in pieces}

    # Overlaps are checked on the convex hulls, since that's the shape Bullet collides. For convex
    # pieces the hull is the mesh itself, so this only changes anything for concave ones
    piece_hulls = {piece: get_hull(piece_verts[piece], piece_tris[piece]) for piece in pieces}
    hull_trees = {
        piece: bvhtree.BVHTree.FromPolygons(hull_verts.tolist(), hull_tris.tolist(), all_triangles=True)
        for piece, (hull_verts, hull_tris) in piece_hulls.items()
    }

    # Test every pair of bounding boxes at once, then only run the slower BVH check on overlapping ones
    mins = np.array([piece_aabbs[p]["min"] for p in pieces])
    maxs = np.array([piece_aabbs[p]["max"] for p in pieces])

    overlap = np.all(
        (mins[:, None] - TOUCH_TOLERANCE <= maxs[None, :]) & (mins[None, :] - TOUCH_TOLERANCE <= maxs[:, None]),
        axis=2,
    )

    rows, cols = np.nonzero(np.triu(overlap, k=1))  # k=1: each pair once, no piece with itself

    touching_pairs = []

    for i, j in zip(rows.tolist(), cols.tolist()):
        a, b = pieces[i], pieces[j]

        # Check for cutting into each other first: a partly buried piece can still have a few
        # corners near the other's surface, which find_contact would take for a face-to-face
        # touch and leave colliding. Pieces that only touch never cross surfaces, so this is
        # empty for them
        (hull_verts_a, hull_tris_a), (hull_verts_b, hull_tris_b) = piece_hulls[a], piece_hulls[b]

        contact = find_overlap_contact(
            hull_trees[a], hull_tris_a, hull_verts_a,
            hull_trees[b], hull_tris_b, hull_verts_b,
        )

        if contact is None:
            contact = find_contained_contact(hull_trees[a], hull_verts_a, hull_trees[b], hull_verts_b)

        if contact is None:
            # Both directions at once: when one piece overhangs the other, only a couple of its
            # corners touch, and the other piece's corners are needed to make an area
            contact = find_contact(
                piece_bvh_trees[a], piece_aabbs[a], piece_verts[a], piece_verts[b],
                tree_b=piece_bvh_trees[b], aabb_b=piece_aabbs[b],
                tris_a=piece_tris[a], tris_b=piece_tris[b],
            )

        if contact is not None:
            touching_pairs.append((a, b, contact))

    return touching_pairs

def connect_touching_pieces(
    pieces: list[bpy.types.Object], 
    break_threshold: float = 0.1, 
    disable_collisions: bool = False, 
    use_breaking: bool = True, 
    constraint_type: ConstraintType | None = "FIXED",
    break_randomness: float = 0,
    break_seed: int = 0
) -> None:
    # None keeps each bond's current type, so remember them before the rebuild deletes them.
    # Bonds that don't exist yet fall back to Fixed
    previous_types = get_constraint_types(pieces) if constraint_type is None else {}

    # Rebuild from scratch so every constraint picks up the current settings
    remove_constraints_between(pieces)

    touching_pairs = get_touching_pieces(pieces)

    add_constraints(touching_pairs, type=constraint_type or "FIXED", break_threshold=break_threshold, disable_collisions=disable_collisions, use_breaking=use_breaking, break_randomness=break_randomness, break_seed=break_seed, pair_types=previous_types)


def get_constraint_types(pieces: list[bpy.types.Object]) -> dict[frozenset, ConstraintType]:
    rigidbody_world = bpy.context.scene.rigidbody_world

    if rigidbody_world is None or rigidbody_world.constraints is None:
        return {}

    names = {piece.name for piece in pieces}

    return {
        frozenset((rbc.object1.name, rbc.object2.name)): rbc.type
        for empty in rigidbody_world.constraints.objects
        if (rbc := empty.rigid_body_constraint) is not None
        and rbc.object1 is not None and rbc.object2 is not None
        and rbc.object1.name in names and rbc.object2.name in names
    }


def add_rigid_bodies(
    pieces: list[bpy.types.Object],
    friction: float = 0.5, 
    bounciness: float = 0, 
    disable_collisions: bool = False, 
    collision_margin: float = 0.04, 
    connect_touching_pieces: bool = True, 
    body_mass: float = 1, 
    collision_shape: str | None = "CONVEX_HULL",
    use_breaking=True,
    body_type: str | None = "ACTIVE",
    start_deactivated: bool = False,
    linear_damping: float = 0.04,
    angular_damping: float = 0.1
) -> None:
    # objects_add also resets the type of pieces that already have a rigid body (to Active when
    # no type is given), so only hand it the pieces that don't have one yet
    new_pieces = [cell for cell in pieces if cell.rigid_body is None]

    if new_pieces:
        bpy.ops.object.select_all(action='DESELECT')

        for cell in new_pieces:
            cell.select_set(True)

        bpy.context.view_layer.objects.active = new_pieces[0]

        # A None body type or collision shape means keep what each piece already has.
        # New pieces have nothing to keep, so they get Blender's defaults
        if body_type is None:
            bpy.ops.rigidbody.objects_add()
        else:
            bpy.ops.rigidbody.objects_add(type=body_type)

        # Put the full selection back, so the user still has every piece selected
        for cell in pieces:
            cell.select_set(True)

    for cell in pieces:
        if body_type is not None:
            cell.rigid_body.type = body_type
        if collision_shape is not None:
            cell.rigid_body.collision_shape = collision_shape
        cell.rigid_body.friction = friction
        cell.rigid_body.restitution = bounciness
        # Animated (kinematic) is left as it is, so applying settings to a keyframed body like a
        # wrecking ball doesn't stop it following its keys. New bodies start with it off
        cell.rigid_body.mass = body_mass
        cell.rigid_body.linear_damping = linear_damping
        cell.rigid_body.angular_damping = angular_damping
        cell.rigid_body.use_margin = True
        cell.rigid_body.collision_margin = collision_margin

        # Asleep pieces hold still until something hits them, then the whole bonded structure
        # wakes together. Starting asleep only works with deactivation on
        if start_deactivated:
            cell.rigid_body.use_deactivation = True
        cell.rigid_body.use_start_deactivated = start_deactivated


COPY_SKIPPED_SETTINGS = {"rna_type"}


def get_rigid_body_settings(obj: bpy.types.Object) -> dict:
    # Every rigid body setting, like Blender's Copy from Active: type, shape, mass, friction,
    # bounciness, margin, damping, deactivation, collision collections and so on
    settings = {}
    for prop in obj.rigid_body.bl_rna.properties:
        if prop.is_readonly or prop.identifier in COPY_SKIPPED_SETTINGS:
            continue
        value = getattr(obj.rigid_body, prop.identifier)
        # Arrays like the collision collections come back as views of the object's own values
        settings[prop.identifier] = value[:] if getattr(prop, "is_array", False) else value
    return settings


def set_rigid_body_settings(targets: list[bpy.types.Object], settings: dict) -> None:
    for target in targets:
        if target.rigid_body is not None:
            for name, value in settings.items():
                setattr(target.rigid_body, name, value)


def add_collision_insets(pieces: list[bpy.types.Object], distance: float = COLLISION_INSET) -> None:
    # Gives each piece the Displace modifier that pulls its simulated shape in, or updates the one
    # it already has. The mesh itself is never changed, so applying again never shrinks it further
    for piece in pieces:
        mesh = piece.data
        piece_distance = distance

        if mesh.vertices:
            co = np.empty(len(mesh.vertices) * 3, dtype=np.float32)
            mesh.vertices.foreach_get("co", co)
            co = co.reshape(-1, 3)
            thinnest = float((co.max(axis=0) - co.min(axis=0)).min())
            piece_distance = min(distance, thinnest * MAX_INSET_FRACTION)

        inset = piece.modifiers.get(INSET_MODIFIER)
        if inset is None or inset.type != "DISPLACE":
            inset = piece.modifiers.new(INSET_MODIFIER, "DISPLACE")

        # With no texture, Displace moves every vertex along its normal by strength * (1 - midlevel)
        inset.texture = None
        inset.direction = "NORMAL"
        inset.space = "LOCAL"
        inset.mid_level = 0
        inset.strength = -piece_distance

        # Base would build the hull from the mesh without the modifier
        if piece.rigid_body is not None and piece.rigid_body.mesh_source == "BASE":
            piece.rigid_body.mesh_source = "DEFORM"


def remove_collision_insets(objects: list[bpy.types.Object]) -> None:
    for obj in objects:
        inset = obj.modifiers.get(INSET_MODIFIER)
        if inset is not None:
            obj.modifiers.remove(inset)


def apply_rigid_bodies_to_selected(friction: float = 0.5,
    bounciness: float = 0, 
    break_threshold: float = 0.1, 
    disable_collisions: bool = False, 
    collision_margin: float = 0.04, 
    connect_touching: bool = True, 
    body_mass: float = 1, 
    collision_shape: str | None = "CONVEX_HULL",
    use_breaking=True,
    constraint_type: ConstraintType | None = "FIXED",
    break_randomness: float = 0,
    break_seed: int = 0,
    body_type: str | None = "ACTIVE",
    start_deactivated: bool = False,
    copy_from: bpy.types.Object | None = None,
    update_bonds: bool = True,
    linear_damping: float = 0.04,
    angular_damping: float = 0.1
) -> list[bpy.types.Object]:
    selected = [mesh for mesh in bpy.context.selected_objects if mesh.type == "MESH"]

    if not selected:
        return selected

    # Read first, since the source is usually selected too and gets the panel's settings below
    copied = get_rigid_body_settings(copy_from) if copy_from is not None and copy_from.rigid_body is not None else None

    add_rigid_bodies(selected, friction, bounciness, disable_collisions, collision_margin, connect_touching, body_mass, collision_shape, use_breaking, body_type=body_type, start_deactivated=start_deactivated, linear_damping=linear_damping, angular_damping=angular_damping)

    # Replaces the panel's body settings, after add_rigid_bodies has made sure every piece has a body
    if copied is not None:
        set_rigid_body_settings(selected, copied)

    # After the rigid bodies exist, so their mesh source can be checked, and before the contacts
    # are found, so bonds are measured on the same shapes Bullet collides
    add_collision_insets(selected)

    settings = bpy.context.scene.kinetic_forge

    # Leaves every bond between the pieces exactly as it is: where it sits, its type and its settings
    if not update_bonds:
        return selected

    if settings.connect_touching:
        connect_touching_pieces(selected, break_threshold=break_threshold, disable_collisions=disable_collisions, use_breaking=use_breaking, constraint_type=constraint_type, break_randomness=break_randomness, break_seed=break_seed)
    else:
        remove_constraints_between(selected)   

    return selected


def add_constraints(
    pairs: list[tuple[bpy.types.Object, 
    bpy.types.Object, 
    Contact]], 
    type: ConstraintType = "FIXED", 
    break_threshold: float = 0.1, 
    disable_collisions: bool = False, 
    use_breaking: bool = True, 
    break_randomness: float = 0,
    break_seed: int = 0,
    pair_types: dict[frozenset, ConstraintType] | None = None
) -> list[bpy.types.Object]:
    # pair_types overrides `type` for specific pairs, keyed by the two objects' names
    pair_types = pair_types or {}

    def type_of(cell: bpy.types.Object, other_cell: bpy.types.Object) -> ConstraintType:
        return pair_types.get(frozenset((cell.name, other_cell.name)), type)

    # Linking empties straight into the rigid body world's constraint collection makes
    # Blender create their constraints in one update, instead of one slow operator call each
    rigidbody_world = bpy.context.scene.rigidbody_world

    if rigidbody_world.constraints is None:
        rigidbody_world.constraints = bpy.data.collections.new("RigidBodyConstraints")

    empties = []

    # users_collection searches every collection on each access, so look it up once per piece
    collection_of: dict[bpy.types.Object, bpy.types.Collection] = {}
    scene = bpy.context.scene
    in_scene = {scene.collection, *scene.collection.children_recursive}

    for cell, other_cell, contact in pairs:
        if cell not in collection_of:
            collection_of[cell] = scene_collection_of(cell, in_scene, scene)

        # Named like Blender's own constraint empties. Blender frees objects in name order, so
        # "Constraint" goes before pieces like "Cube_cell", while "Empty" went after them, which
        # left constraints pointing at already freed bodies and seemed to crash Blender on undo
        empty = bpy.data.objects.new("Constraint", None)
        empty.empty_display_size = 0.1
        empty.location = contact.point
        empty.rotation_euler = constraint_rotation(type_of(cell, other_cell), contact.normal, contact.long_axis).to_euler()
        collection_of[cell].objects.link(empty)
        rigidbody_world.constraints.objects.link(empty)
        empties.append(empty)

    bpy.context.view_layer.update()

    # Seeded, so applying again with the same settings gives the same breaks
    rng = random.Random(break_seed)

    for empty, (cell, other_cell, contact) in zip(empties, pairs):
        rbc = empty.rigid_body_constraint
        rbc.type = type_of(cell, other_cell)
        rbc.object1 = cell
        rbc.object2 = other_cell
        # Overlapping pieces always ignore each other, since colliding while overlapping is what
        # throws them apart on the first frame
        rbc.disable_collisions = disable_collisions or contact.overlapping
        rbc.use_breaking = use_breaking
        # Scale rather than offset, so the variation stays proportional to the threshold
        rbc.breaking_threshold = break_threshold * (1 + rng.uniform(-break_randomness, break_randomness))

    return empties


def scene_collection_of(obj: bpy.types.Object, in_scene: set[bpy.types.Collection], scene: bpy.types.Scene) -> bpy.types.Collection:
    # The first of the piece's collections that's actually in the scene. A piece can also be in
    # collections that aren't (unlinked ones, or the rigid body world's), and a bond put in one of
    # those isn't in the scene either, so the next Apply takes it out as a leftover
    return next((c for c in obj.users_collection if c in in_scene), scene.collection)


def add_constraint(cell: bpy.types.Object, other_cell: bpy.types.Object, contact: Contact, type: ConstraintType = "FIXED", break_threshold: float = 0.1) -> bpy.types.Object:
    return add_constraints([(cell, other_cell, contact)], type, break_threshold)[0]
