# Run from Blender's Text Editor (Alt+P), in a NEW text block.
# Replays the first frames under different collision setups to find which pieces start the blow-up.
# Every change is put back afterwards, even if something fails.
import bpy
from mathutils.bvhtree import BVHTree

FRAMES = 2      # frames to step per experiment; the blow-up happens on the first one
NEAR = 0.05     # pieces closer than this at rest can be in contact
WORST = 6       # how many of the worst movers to inspect

scene = bpy.context.scene
world = scene.rigidbody_world
start = scene.frame_start
original_frame = scene.frame_current

bodies = [o for o in scene.objects if o.rigid_body and o.type == "MESH"]
active = [o for o in bodies if o.rigid_body.type == "ACTIVE"]
constraints = [e.rigid_body_constraint for e in (world.constraints.objects if world.constraints else [])
               if e.rigid_body_constraint]


def part_of(obj) -> str:
    # "Cube.001_cell.012" -> "Cube.001"; anything else is its own part
    return obj.name.split("_cell")[0]


parts = sorted({part_of(o) for o in bodies})


def run() -> dict[str, float]:
    # Going back to the start frame resets the simulation, so each run starts clean
    scene.frame_set(start)
    rest = {o.name: o.matrix_world.translation.copy() for o in active}
    for frame in range(start + 1, start + FRAMES + 1):
        scene.frame_set(frame)
    return {o.name: (o.matrix_world.translation - rest[o.name]).length for o in active}


def per_part(moved: dict[str, float]) -> dict[str, float]:
    result = {}
    for o in active:
        result[part_of(o)] = max(result.get(part_of(o), 0), moved[o.name])
    return result


def set_collections(assign):
    saved = [(o, tuple(o.rigid_body.collision_collections)) for o in bodies]
    for o in bodies:
        o.rigid_body.collision_collections = assign(o)
    return lambda: [setattr(o.rigid_body, "collision_collections", c) for o, c in saved]


def each_part_alone():
    # Each part in its own collection, so pieces only collide with pieces of the same part.
    # Non-piece objects (the ground) go in every collection, so everything still lands on it
    index = {p: i % 20 for i, p in enumerate(p for p in parts if any(part_of(o) == p and "_cell" in o.name for o in bodies))}
    def assign(o):
        if "_cell" not in o.name:
            return [True] * 20
        return [i == index[part_of(o)] for i in range(20)]
    return set_collections(assign)


def nothing_collides():
    return set_collections(lambda o: [False] * 20)


def each_part_alone_no_ground():
    # Like each_part_alone, but the ground collides with nothing
    restore = each_part_alone()
    for o in bodies:
        if "_cell" not in o.name:
            o.rigid_body.collision_collections = [False] * 20
    return restore


def bonded_never_share_collection():
    # Colour the bond graph so bonded pieces always get different collision collections. Blender
    # then never collides a bonded pair, without relying on the constraints' Disable Collisions.
    # Unbonded pieces with the same colour still collide. The ground is in every collection
    neighbours = {}
    for c in constraints:
        if c.object1 and c.object2 and c.enabled:
            neighbours.setdefault(c.object1.name, set()).add(c.object2.name)
            neighbours.setdefault(c.object2.name, set()).add(c.object1.name)

    colour = {}
    pieces = sorted((o for o in bodies if "_cell" in o.name), key=lambda o: -len(neighbours.get(o.name, ())))
    for o in pieces:
        taken = {colour[n] for n in neighbours.get(o.name, ()) if n in colour}
        colour[o.name] = next(i for i in range(10_000) if i not in taken)

    used = max(colour.values(), default=0) + 1
    if used > 20:
        print(f"  (bond graph needs {used} colours but there are only 20 collections; some bonded pairs share one)")

    def assign(o):
        if "_cell" not in o.name:
            return [True] * 20
        return [i == colour[o.name] % 20 for i in range(20)]
    return set_collections(assign)


def margin_forced(value):
    # Tick Margin so the value below is definitely used, instead of whatever Bullet falls back to
    def switch():
        saved = [(o, o.rigid_body.use_margin, o.rigid_body.collision_margin) for o in bodies]
        for o in bodies:
            o.rigid_body.use_margin = True
            o.rigid_body.collision_margin = value
        return lambda: [(setattr(o.rigid_body, "use_margin", u), setattr(o.rigid_body, "collision_margin", m))
                        for o, u, m in saved]
    return switch


def shape_forced(shape):
    # Every fracture piece collides as this shape instead, to see whether the hulls are the problem
    def switch():
        cells = [o for o in bodies if "_cell" in o.name]
        saved = [(o, o.rigid_body.collision_shape) for o in cells]
        for o in cells:
            o.rigid_body.collision_shape = shape
        return lambda: [setattr(o.rigid_body, "collision_shape", s) for o, s in saved]
    return switch


experiments = [
    ("baseline (nothing changed)", None),
    ("every piece collides as a BOX", shape_forced("BOX")),
    ("every piece collides as its MESH", shape_forced("MESH")),
    ("Margin ticked, margin 0", margin_forced(0.0)),
    ("Margin ticked, margin 0.04 (Bullet's default)", margin_forced(0.04)),
    ("bonded pieces never share a collection", bonded_never_share_collection),
    ("each part only collides with itself (+ ground)", each_part_alone),
    ("each part only collides with itself, NO ground", each_part_alone_no_ground),
    ("no collisions at all", nothing_collides),
]

if world.point_cache.is_baked:
    print("The rigid body cache is BAKED, so changes won't re-simulate. "
          "Free it first (Scene > Rigid Body World > Cache > Delete Bake).")
else:
    import time
    print("\n" + "=" * 70)
    print(f"{len(bodies)} rigid bodies, {len(constraints)} constraints", flush=True)
    print(f"Max movement in {FRAMES} frame(s), per part:")
    print("  " + " " * 48 + "".join(f"{p[:12]:>13s}" for p in parts if p in {part_of(o) for o in active}), flush=True)
    results = {}
    for label, switch in experiments:
        run_start = time.time()
        restore = switch() if switch else None
        try:
            moved = run()
        finally:
            if restore:
                restore()
        results[switch] = moved
        movement = per_part(moved)
        print(f"  {label:48s}" + "".join(f"{movement.get(p, 0):13.3f}" for p in parts if p in movement)
              + f"   ({time.time() - run_start:.1f}s)", flush=True)
    print("=" * 70)

    # ---- who could each of the worst movers be colliding with? ------------------------------
    scene.frame_set(start)

    bonded = {}
    for c in constraints:
        if c.object1 and c.object2:
            bonded[frozenset((c.object1.name, c.object2.name))] = c

    def tree_of(o):
        verts = [o.matrix_world @ v.co for v in o.data.vertices]
        return BVHTree.FromPolygons(verts, [tuple(p.vertices) for p in o.data.polygons]), verts

    trees = {o.name: tree_of(o) for o in bodies}

    # The worst movers when each part only hits itself, so debris thrown at other parts
    # doesn't crowd out the pieces that actually start it
    baseline = results[each_part_alone]
    worst = sorted(baseline, key=baseline.get, reverse=True)[:WORST]


    print(f"Pieces within {NEAR} of the worst movers at rest (number = gap, OVERLAP = surfaces cross):", flush=True)
    for name in worst:
        tree, verts = trees[name]
        unbonded, bonded_colliding, bonded_ok = [], [], 0
        for o in bodies:
            if o.name == name:
                continue
            other_tree, other_verts = trees[o.name]
            crossing = bool(tree.overlap(other_tree))
            gap = 0.0 if crossing else min(
                min((tree.find_nearest(v)[3] for v in other_verts), default=1e9),
                min((other_tree.find_nearest(v)[3] for v in verts), default=1e9),
            )
            if gap > NEAR:
                continue
            bond = bonded.get(frozenset((name, o.name)))
            label = f"{o.name} ({'OVERLAP' if crossing else f'{gap:.4f}'})"
            if bond is None:
                unbonded.append(label)
            elif not bond.disable_collisions:
                bonded_colliding.append(label)
            else:
                bonded_ok += 1
        obj = bpy.data.objects[name]
        print(f"  {name} (moved {baseline[name]:.2f}, shape {obj.rigid_body.collision_shape}): "
              f"{bonded_ok} near bonded neighbours with collisions off")
        if unbonded:
            print(f"    near but UNBONDED: {', '.join(unbonded[:8])}")
        if bonded_colliding:
            print(f"    near, bonded, but COLLISIONS ON: {', '.join(bonded_colliding[:8])}")
        if not unbonded and not bonded_colliding:
            print("    no unbonded or colliding neighbours at all")
    print("=" * 70)

    # ---- every close pair with nothing stopping them colliding, across the whole structure ----
    # Bullet may inflate each hull by its margin, so pieces a few cm apart can already overlap
    GAP_LIMIT = 0.1
    cells = [o for o in bodies if "_cell" in o.name]
    boxes = {}
    for o in cells:
        _tree, verts = trees[o.name]
        lo = [min(v[k] for v in verts) for k in range(3)]
        hi = [max(v[k] for v in verts) for k in range(3)]
        boxes[o.name] = (lo, hi)

    close = []
    for i, a in enumerate(cells):
        lo_a, hi_a = boxes[a.name]
        for b in cells[i + 1:]:
            lo_b, hi_b = boxes[b.name]
            if any(lo_a[k] - GAP_LIMIT > hi_b[k] or lo_b[k] - GAP_LIMIT > hi_a[k] for k in range(3)):
                continue
            bond = bonded.get(frozenset((a.name, b.name)))
            if bond is not None and bond.disable_collisions:
                continue
            tree_a, verts_a = trees[a.name]
            tree_b, verts_b = trees[b.name]
            gap = 0.0 if tree_a.overlap(tree_b) else min(
                min(tree_a.find_nearest(v)[3] for v in verts_b),
                min(tree_b.find_nearest(v)[3] for v in verts_a),
            )
            if gap <= GAP_LIMIT:
                close.append((gap, a.name, b.name, "bonded, collisions ON" if bond else "UNBONDED"))

    close.sort()
    print(f"{len(close)} pairs closer than {GAP_LIMIT} with nothing stopping them colliding (closest first):")
    for gap, a, b, state in close[:15]:
        print(f"  {gap:.4f}  {a} <-> {b}  [{state}]")
    print("=" * 70)


# One clean run with everything restored, so the cache matches the scene again
scene.frame_set(start)
scene.frame_set(original_frame)
