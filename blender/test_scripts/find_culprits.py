# Run from Blender's Text Editor (Alt+P), in a NEW text block.
# Finds the smallest set of pieces whose collisions have to be switched off to stop the blow-up,
# by switching groups of pieces off and narrowing down. Then prints what's unusual about them,
# and for a few of them, which other pieces they're actually colliding with.
# Every change is put back afterwards, even if something fails. Takes a few minutes.
import time

import bmesh
import bpy
from mathutils import Vector
from mathutils.bvhtree import BVHTree

PART = "Cube.001"   # the part that blows itself up
FRAMES = 2
CALM = 0.1          # max movement (m) that counts as "no blow-up"; gravity alone gives ~0.04
TIME_LIMIT = 300    # seconds; stops narrowing down after this and reports what it has
PARTNER_CULPRITS = 3        # how many culprits to find collision partners for
PARTNER_TIME_LIMIT = 300    # seconds for the partner search
started = time.time()

scene = bpy.context.scene
world = scene.rigidbody_world
start = scene.frame_start
original_frame = scene.frame_current

bodies = [o for o in scene.objects if o.rigid_body and o.type == "MESH"]
active = [o for o in bodies if o.rigid_body.type == "ACTIVE"]
pieces = [o for o in bodies if o.name.startswith(PART + "_cell")]
saved = {o.name: tuple(o.rigid_body.collision_collections) for o in bodies}
runs = 0
last_mover = ""  # the piece that moved furthest in the last run


def blowup_with_off(off: set[str]) -> float:
    # Max movement of PART's pieces with collisions switched off for the named pieces
    global runs
    runs += 1
    run_start = time.time()
    for o in pieces:
        o.rigid_body.collision_collections = [False] * 20 if o.name in off else saved[o.name]
    scene.frame_set(start)
    rest = {o.name: o.matrix_world.translation.copy() for o in pieces}
    for frame in range(start + 1, start + FRAMES + 1):
        scene.frame_set(frame)
    global last_mover
    offsets = {o.name: o.matrix_world.translation - rest[o.name] for o in pieces}
    last_mover = max(offsets, key=lambda n: offsets[n].length)
    moved = offsets[last_mover].length
    # flush, so the console shows progress while Blender's window is busy
    print(f"  run {runs}: {len(off)} off -> moved {moved:.3f} ({time.time() - run_start:.1f}s)", flush=True)
    return moved


def describe(o) -> str:
    mesh = o.data
    bm = bmesh.new()
    try:
        bm.from_mesh(mesh)
        volume = bm.calc_volume(signed=False)
        open_edges = sum(1 for e in bm.edges if not e.is_manifold)
        hull = bmesh.new()
        try:
            for v in bm.verts:
                hull.verts.new(v.co)
            bmesh.ops.convex_hull(hull, input=hull.verts[:])
            hull_volume = hull.calc_volume(signed=False)
        finally:
            hull.free()
    finally:
        bm.free()
    dims = sorted(o.dimensions)
    fill = volume / hull_volume if hull_volume > 1e-12 else 0
    notes = [
        f"{len(mesh.vertices)} verts / {len(mesh.polygons)} faces",
        f"dimensions {tuple(round(d, 3) for d in o.dimensions)}",
        f"volume {volume:.4f}, fills {fill:.0%} of its hull",
    ]
    if open_edges:
        notes.append(f"!! {open_edges} OPEN edges (mesh not closed)")
    if fill < 0.85:
        notes.append("!! CONCAVE (hull much bigger than the piece)")
    if dims[0] < 0.02 * dims[2]:
        notes.append("!! SLIVER (almost flat)")
    if volume < 1e-6:
        notes.append("!! ZERO volume")
    return "; ".join(notes)


try:
    if world.point_cache.is_baked:
        raise RuntimeError("The rigid body cache is BAKED. Free it first (Scene > Rigid Body World > Cache > Delete Bake).")

    print("\n" + "=" * 70)
    everything = {o.name for o in pieces}
    print(f"{len(pieces)} {PART} pieces, {len(bodies)} rigid bodies in total", flush=True)
    if not pieces:
        raise RuntimeError(f"No pieces named {PART}_cell...; set PART at the top of the script")
    print(f"  nothing off: {blowup_with_off(set()):.3f}")
    print(f"  all {PART} pieces off: {blowup_with_off(everything):.3f}")

    # Start with every piece off (calm), then switch chunks back on whenever it stays calm.
    # What's left off at the end is a minimal set that has to be off
    off = sorted(everything)
    chunk = max(1, len(off) // 2)
    out_of_time = False
    while chunk >= 1 and not out_of_time:
        i = 0
        while i < len(off):
            if time.time() - started > TIME_LIMIT:
                out_of_time = True
                print(f"  stopped after {TIME_LIMIT}s; the list below may still contain innocent pieces", flush=True)
                break
            trial = off[:i] + off[i + chunk:]
            if blowup_with_off(set(trial)) < CALM:
                off = trial          # still calm without these off, so they're innocent
            else:
                i += chunk           # needed: keep them off and move on
        if chunk == 1:
            break
        chunk = max(1, chunk // 2)

    final = blowup_with_off(set(off))
    print(f"\nSwitching off collisions for just these {len(off)} piece(s) stops it "
          f"(movement {final:.3f}, {runs} runs):")
    for name in off:
        print(f"  {name}: {describe(bpy.data.objects[name])}")
    print("=" * 70, flush=True)

    # ---- who is each culprit actually colliding with? ------------------------------------------
    # With every other culprit off, the culprit's collisions on their own are enough to blow it up.
    # Then the same narrowing down, but over which OTHER pieces have to be colliding for that
    bonds = {}
    for empty in (world.constraints.objects if world.constraints else []):
        rbc = empty.rigid_body_constraint
        if rbc and rbc.object1 and rbc.object2:
            bonds[frozenset((rbc.object1.name, rbc.object2.name))] = rbc

    def world_tree(o):
        verts = [o.matrix_world @ v.co for v in o.data.vertices]
        return BVHTree.FromPolygons(verts, [tuple(p.vertices) for p in o.data.polygons]), verts

    def gap_between(a, b) -> str:
        tree_a, verts_a = world_tree(a)
        tree_b, verts_b = world_tree(b)
        if tree_a.overlap(tree_b):
            return "OVERLAPPING"
        gap = min(min(tree_a.find_nearest(v)[3] for v in verts_b), min(tree_b.find_nearest(v)[3] for v in verts_a))
        return f"gap {gap:.4f}"

    def centre(o) -> tuple:
        return tuple(round(c, 2) for c in sum((o.matrix_world @ Vector(c) for c in o.bound_box), Vector()) / 8)

    partner_started = time.time()
    scene.frame_set(start)  # measure gaps at rest

    for culprit in off[:PARTNER_CULPRITS]:
        if time.time() - partner_started > PARTNER_TIME_LIMIT:
            print("  partner search out of time")
            break

        other_culprits = set(off) - {culprit}
        print(f"\nPartners of {culprit}:", flush=True)
        if blowup_with_off(other_culprits) < CALM:
            print("  calm with only this culprit colliding; it needs another culprit as well")
            continue

        # Pieces that may be on, besides the culprit: everything except the other culprits
        candidates = sorted(everything - set(off))

        def explodes_with(partners: list[str]) -> bool:
            return blowup_with_off(everything - {culprit} - set(partners)) >= CALM

        if explodes_with([]):
            print(f"  blows up with no other piece colliding; the piece that moved: {last_mover}")
            # Which non-piece body is it, if any? Switch each off in turn, then all of them
            others = [o for o in bodies if not o.name.startswith(PART + "_cell")]
            for test in [[o] for o in others] + [others]:
                for o in test:
                    o.rigid_body.collision_collections = [False] * 20
                try:
                    moved = blowup_with_off(everything - {culprit})
                finally:
                    for o in test:
                        o.rigid_body.collision_collections = saved[o.name]
                label = ", ".join(o.name for o in test)
                print(f"    with {label} colliding with nothing: moved {moved:.3f}, furthest: {last_mover}")

            # Colliding with nothing, yet it moves: is it its own bonds?
            own = [c for key, c in bonds.items() if culprit in key]
            print(f"    it has {len(own)} bonds; collisions disabled on {sum(c.disable_collisions for c in own)}")
            for label, attribute, value in (
                ("its bonds switched OFF", "enabled", False),
                ("its bonds' Disable Collisions UNTICKED", "disable_collisions", False),
            ):
                before = [getattr(c, attribute) for c in own]
                for c in own:
                    setattr(c, attribute, value)
                try:
                    moved = blowup_with_off(everything - {culprit})
                finally:
                    for c, b in zip(own, before):
                        setattr(c, attribute, b)
                print(f"    with {label}: moved {moved:.3f}, furthest: {last_mover}")

            # Which way it goes, and how much it turns, in the normal culprit-only run
            obj = bpy.data.objects[culprit]
            scene.frame_set(start)
            rest = obj.matrix_world.copy()
            blowup_with_off(everything - {culprit})
            offset = obj.matrix_world.translation - rest.translation
            turned = rest.to_quaternion().rotation_difference(obj.matrix_world.to_quaternion()).angle
            print(f"    it moves {tuple(round(v, 3) for v in offset)} and turns {turned * 57.3:.1f} degrees")
            continue

        partners = list(candidates)
        chunk = max(1, len(partners) // 2)
        while chunk >= 1:
            i = 0
            while i < len(partners):
                if time.time() - partner_started > PARTNER_TIME_LIMIT:
                    break
                trial = partners[:i] + partners[i + chunk:]
                if explodes_with(trial):
                    partners = trial     # still blows up without these, so they're not needed
                else:
                    i += chunk
            if chunk == 1:
                break
            chunk = max(1, chunk // 2)

        # The search left the scene a couple of frames in, so go back to the rest positions
        for o in pieces:
            o.rigid_body.collision_collections = saved[o.name]
        scene.frame_set(start)

        a = bpy.data.objects[culprit]
        for partner in partners:
            b = bpy.data.objects[partner]
            bond = bonds.get(frozenset((culprit, partner)))
            bond_state = "NOT bonded" if bond is None else f"bonded, collisions {'OFF' if bond.disable_collisions else 'ON'}"
            print(f"  {culprit} <-> {partner}: {gap_between(a, b)}, {bond_state}")
            print(f"    {culprit}: centre {centre(a)}, dims {tuple(round(d, 2) for d in a.dimensions)}")
            print(f"    {partner}: centre {centre(b)}, dims {tuple(round(d, 2) for d in b.dimensions)}")
        if partners:
            names = ", ".join(f'"{n}"' for n in [culprit] + partners)
            print(f"  To look at them, paste in the console:  "
                  f"[o.select_set(o.name in ({names},)) for o in C.scene.objects]  then press Numpad /")
    print("=" * 70)
finally:
    for o in bodies:
        o.rigid_body.collision_collections = saved[o.name]
    scene.frame_set(start)
    scene.frame_set(original_frame)
