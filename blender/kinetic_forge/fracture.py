import secrets

import addon_utils
import bmesh
import bpy

from .seeds import create_seed_object, sample_seeds, world_bounds

# Module names Cell Fracture has had: the current extension and the old bundled add-on
CELL_FRACTURE_MODULE_NAMES = ("cell_fracture", "object_fracture_cell")
# Pieces fit together exactly. Apply pulls their simulated shapes in slightly with a modifier
# (physics.COLLISION_INSET), so they don't collide with each other from the first frame
CELL_FRACTURE_MARGIN = 0

# Pieces filling less of their convex hull than this are concave enough to blow the simulation up
MIN_HULL_FILL = 0.85
# Set on problem pieces, holding how much of their hull they fill
CONCAVE_PROPERTY = "kf_concave"
# Concave pieces are cut along their inward-folding edges, at most this many times each
MAX_CUTS = 8
# How many inward-folding edges of a piece are tried as a place to cut
MAX_CUT_CANDIDATES = 12
# A cut is only made if its smaller side has at least this fraction of the piece's volume
MIN_CUT_PART = 0.02
# Vertices closer than this are merged within each piece. Each piece is welded on its own, so
# this never joins separate pieces
WELD_DISTANCE = 0.00001
# Pieces with less than this fraction of the median piece's volume are deleted as debris
MIN_VOLUME_FRACTION = 0.001


class CellFractureMissing(Exception):
    pass


def cell_fracture_loaded() -> bool:
    return hasattr(bpy.types, "OBJECT_OT_add_fracture_cell_objects")


def ensure_cell_fracture() -> None:
    if cell_fracture_loaded():
        return

    # Enable it if it's installed but turned off, whichever repository it came from
    for module in addon_utils.modules():
        if module.__name__.split(".")[-1] in CELL_FRACTURE_MODULE_NAMES:
            bpy.ops.preferences.addon_enable(module=module.__name__)
            break

    if not cell_fracture_loaded():
        raise CellFractureMissing(
            "Kinetic Forge needs the Cell Fracture extension. "
            "Install it from Edit > Preferences > Get Extensions."
        )


def concave_reason(obj: bpy.types.Object, min_fill: float = MIN_HULL_FILL) -> str | None:
    # Bullet collides a piece's convex hull, not its mesh. A cell that wrapped around an inside
    # corner comes out as two arms with an empty notch between them, and its hull fills that notch
    # in, so it overlaps whatever sits there from the first frame. Returns why the piece is a
    # problem, or None if it's fine
    bm = bmesh.new()

    try:
        bm.from_mesh(obj.data)

        # Only this copy is changed. Faces that don't share vertices would make every edge look
        # open, and faces wound different ways cancel out part of the volume
        bmesh.ops.remove_doubles(bm, verts=bm.verts[:], dist=1e-5)
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])

        # Cell Fracture sometimes leaves a small hole in a piece. That alone doesn't matter, since
        # Bullet only uses the hull, and the missing face barely changes the volume, so every
        # piece is judged on how much of its hull it fills
        volume = bm.calc_volume(signed=False)

        hull = bmesh.new()
        try:
            for vert in bm.verts:
                hull.verts.new(vert.co)
            # Points left inside the hull stay loose and don't count towards its volume
            bmesh.ops.convex_hull(hull, input=hull.verts[:])
            hull_volume = hull.calc_volume(signed=False)
        finally:
            hull.free()
    finally:
        bm.free()

    # A flat piece has no hull volume to compare against
    if hull_volume <= 1e-12:
        return None

    fill = volume / hull_volume
    return f"{fill:.0%} of hull" if fill < min_fill else None


def flag_concave_pieces(pieces: list[bpy.types.Object]) -> list[bpy.types.Object]:
    flagged = []

    for piece in pieces:
        reason = concave_reason(piece)

        if reason:
            piece[CONCAVE_PROPERTY] = reason
            flagged.append(piece)
        elif CONCAVE_PROPERTY in piece:
            del piece[CONCAVE_PROPERTY]

    return flagged


def hull_volume(points) -> float:
    # Depends only on where the points are, so holes in a mesh don't affect it
    hull = bmesh.new()

    try:
        for co in points:
            hull.verts.new(co)
        # Points left inside the hull stay loose and don't count towards its volume
        bmesh.ops.convex_hull(hull, input=hull.verts[:])
        return hull.calc_volume(signed=False)
    finally:
        hull.free()


def clean_pieces(pieces: list[bpy.types.Object]) -> list[bpy.types.Object]:
    # Cell Fracture can hand back pieces whose faces sit in the right places but don't share
    # vertices, so they never form a closed solid. Volumes, inside checks and hulls all assume
    # closed pieces, and splitting an open piece only makes it worse. Returns the pieces that
    # are kept: debris too small to matter is deleted, since it would still get a full mass
    volumes = {}

    for piece in pieces:
        mesh = piece.data
        bm = bmesh.new()

        try:
            bm.from_mesh(mesh)
            bmesh.ops.remove_doubles(bm, verts=bm.verts[:], dist=WELD_DISTANCE)
            # Faces wound different ways would cancel out part of the volume
            bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
            bm.to_mesh(mesh)
            # Sized by its hull, not its own volume: a piece that's still open after welding adds
            # up to almost nothing, which made whole pieces look like debris and get deleted
            volumes[piece] = hull_volume([vert.co for vert in bm.verts])
        finally:
            bm.free()

        mesh.update()

    if not volumes:
        return []

    ordered = sorted(volumes.values())
    median = ordered[len(ordered) // 2]
    debris = [piece for piece, volume in volumes.items() if volume < median * MIN_VOLUME_FRACTION]

    for piece in debris:
        bpy.data.objects.remove(piece)

    return [piece for piece in pieces if piece not in debris]


def is_concave_edge(edge: bmesh.types.BMEdge, tolerance: float) -> bool:
    # An inward-folding edge, like the inside corner of an L: the second face sits in front of
    # the first face's plane instead of behind it. Needs outward-facing normals
    if len(edge.link_faces) != 2:
        return False

    face_a, face_b = edge.link_faces
    return (face_b.calc_center_median() - edge.verts[0].co).dot(face_a.normal) > tolerance


def cut_half(bm: bmesh.types.BMesh, plane_co, plane_no, keep_behind: bool, tolerance: float) -> bmesh.types.BMesh | None:
    # One side of the plane as its own closed mesh, or None if that doesn't work out cleanly.
    # The plane is always one of the piece's own faces, so faces lie exactly on it, and Blender's
    # own clearing can't tell which side those belong to. So the cut only splits faces, and each
    # face is then sorted here: by which side its center is on, or, for a face lying on the
    # plane, by which way it faces. A face facing along the plane bounds the solid behind it
    part = bm.copy()
    bmesh.ops.bisect_plane(
        part,
        geom=part.verts[:] + part.edges[:] + part.faces[:],
        dist=tolerance,
        plane_co=plane_co,
        plane_no=plane_no,
    )

    def behind(face) -> bool:
        offset = (face.calc_center_median() - plane_co).dot(plane_no)
        if abs(offset) <= tolerance:
            return face.normal.dot(plane_no) > 0
        return offset < 0

    other_side = [face for face in part.faces if behind(face) != keep_behind]
    bmesh.ops.delete(part, geom=other_side, context="FACES_ONLY")
    loose_edges = [edge for edge in part.edges if not edge.link_faces]
    bmesh.ops.delete(part, geom=loose_edges, context="EDGES")
    loose_verts = [vert for vert in part.verts if not vert.link_edges]
    bmesh.ops.delete(part, geom=loose_verts, context="VERTS")

    if not part.faces:
        part.free()
        return None

    open_edges = [edge for edge in part.edges if edge.is_boundary]
    if open_edges:
        cap = bmesh.ops.holes_fill(part, edges=open_edges, sides=0)
        # The cap can be an L-shaped polygon itself, which only triangulates reliably this way
        bmesh.ops.triangulate(part, faces=cap["faces"])

    bmesh.ops.recalc_face_normals(part, faces=part.faces[:])

    # Anything not closed after capping is a cut that went wrong
    if any(not edge.is_manifold for edge in part.edges):
        part.free()
        return None

    return part


def best_cut(bm: bmesh.types.BMesh) -> tuple[bmesh.types.BMesh, bmesh.types.BMesh] | None:
    # Tries the plane of each face at each inward-folding edge, and keeps the cut whose smaller
    # side is biggest, so it doesn't shave off slivers. None if the piece is already convex
    corners = [v.co for v in bm.verts]
    size = max((a - b).length for a in corners[:1] for b in corners) if corners else 0
    tolerance = max(size, 1e-6) * 1e-4

    volume = bm.calc_volume(signed=False)
    concave = [edge for edge in bm.edges if is_concave_edge(edge, tolerance)][:MAX_CUT_CANDIDATES]

    best = None
    best_smaller = volume * MIN_CUT_PART

    # Much finer than the concave-edge tolerance, so faces near the cut aren't taken as lying on it
    cut_tolerance = max(size, 1e-6) * 1e-6

    for edge in concave:
        for face in edge.link_faces:
            plane_co = edge.verts[0].co.copy()
            plane_no = face.normal.copy()

            # Each half stops half Cell Fracture's margin short of the plane, so the halves end up
            # the same distance apart as its own pieces
            shift = plane_no * (CELL_FRACTURE_MARGIN / 2)
            behind = cut_half(bm, plane_co - shift, plane_no, keep_behind=True, tolerance=cut_tolerance)
            in_front = cut_half(bm, plane_co + shift, plane_no, keep_behind=False, tolerance=cut_tolerance)

            if behind is None or in_front is None:
                for half in (behind, in_front):
                    if half is not None:
                        half.free()
                continue

            behind_volume = behind.calc_volume(signed=False)
            in_front_volume = in_front.calc_volume(signed=False)
            smaller = min(behind_volume, in_front_volume)

            # The two halves have to add back up to the piece, or the cut lost or doubled something
            adds_up = abs(behind_volume + in_front_volume - volume) <= volume * 0.01

            if adds_up and smaller > best_smaller:
                if best:
                    best[0].free()
                    best[1].free()
                best, best_smaller = (behind, in_front), smaller
            else:
                behind.free()
                in_front.free()

    return best


def convex_parts(bm: bmesh.types.BMesh) -> list[bmesh.types.BMesh]:
    # Keeps cutting along inward-folding edges until every part is convex: an L takes one cut,
    # a T two. Takes ownership of bm
    done = []
    todo = [bm]
    cuts = 0

    while todo:
        part = todo.pop()
        halves = best_cut(part) if cuts < MAX_CUTS else None

        if halves is None:
            done.append(part)
        else:
            part.free()
            cuts += 1
            todo.extend(halves)

    return done


def split_concave_pieces(pieces: list[bpy.types.Object], cell_collection: bpy.types.Collection) -> list[bpy.types.Object]:
    # A cell that contains a joint (where a beam meets a post) comes out as an L or T, whose hull
    # fills the notch. Cutting along the notch's inside corner splits it into convex parts
    result = []

    for piece in pieces:
        if CONCAVE_PROPERTY not in piece:
            result.append(piece)
            continue

        bm = bmesh.new()
        bm.from_mesh(piece.data)
        bmesh.ops.recalc_face_normals(bm, faces=bm.faces[:])
        parts = convex_parts(bm)

        if len(parts) < 2:
            for part in parts:
                part.free()
            result.append(piece)
            continue

        new_pieces = []
        for part in parts:
            mesh = bpy.data.meshes.new(piece.data.name)
            part.to_mesh(mesh)
            part.free()

            for material in piece.data.materials:
                mesh.materials.append(material)

            new_piece = bpy.data.objects.new(f"{piece.name}_part", mesh)
            new_piece.matrix_world = piece.matrix_world.copy()
            cell_collection.objects.link(new_piece)
            new_pieces.append(new_piece)

        bpy.data.objects.remove(piece)
        finish_pieces(new_pieces)
        result.extend(new_pieces)

    return result


def fracture_object(obj: bpy.types.Object, seed_count: int, cell_collection: bpy.types.Collection) -> list[bpy.types.Object]:
    bpy.ops.object.select_all(action="DESELECT")
    obj.select_set(True)
    bpy.context.view_layer.objects.active = obj
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)

    bb_min, bb_max = world_bounds(obj)
    seeds = sample_seeds(obj, seed_count, bb_min, bb_max)

    # Fewer than two seeds would give back the same shape
    if len(seeds) < 2:
        return []

    seed_obj = create_seed_object(seeds, obj)

    existing = set(cell_collection.objects)

    with bpy.context.temp_override(collection=cell_collection):
        bpy.ops.object.add_fracture_cell_objects(
            source={'VERT_CHILD'},
            source_limit=0,
            margin=CELL_FRACTURE_MARGIN,
            use_debug_redraw=False,
        )

    pieces = [o for o in cell_collection.objects if o not in existing and o.type == 'MESH']

    bpy.data.meshes.remove(seed_obj.data)

    # Before anything measures them: origins, concavity and later splits all need closed pieces
    pieces = clean_pieces(pieces)

    # Keep the original if Cell Fracture made nothing, rather than losing its geometry
    if not pieces:
        return []

    finish_pieces(pieces)

    bpy.data.objects.remove(obj)
    return pieces


def finish_pieces(pieces: list[bpy.types.Object]) -> None:
    # Rigid bodies spin around their origin, so put it at each piece's center of mass
    bpy.ops.object.select_all(action="DESELECT")
    for piece in pieces:
        piece.select_set(True)
    bpy.context.view_layer.objects.active = pieces[0]
    bpy.ops.object.origin_set(type="ORIGIN_CENTER_OF_VOLUME", center="MEDIAN")

    flag_concave_pieces(pieces)


def fracture(objects: list[bpy.types.Object], seed_count: int = 50, friction: float = 0.5, bounciness: float = 0, split_concave: bool = True) -> bpy.types.Collection | None:
    objects = [o for o in objects if o.type == 'MESH']

    if not objects:
        return None

    ensure_cell_fracture()

    cell_collection = bpy.data.collections.new(name=f"kinetic_forge_cells_{secrets.token_hex(8)}")
    bpy.context.scene.collection.children.link(cell_collection)

    # Each original object's pieces get their own collection inside cell_collection
    pieces_per_object = []

    for obj in objects:
        # Read the name now, since fracture_object deletes the original object
        part_collection = bpy.data.collections.new(name=obj.name)
        cell_collection.children.link(part_collection)
        pieces = fracture_object(obj, seed_count, part_collection)

        if split_concave:
            pieces = split_concave_pieces(pieces, part_collection)

        pieces_per_object.append(pieces)
        

    all_pieces = [piece for pieces in pieces_per_object for piece in pieces]

    if not all_pieces:
        return cell_collection

    # add_rigid_bodies(all_pieces, friction, bounciness)

    # Only connect pieces that came from the same original object
    # for pieces in pieces_per_object:
    #     connect_touching_cells(pieces, cell_collection)

    return cell_collection
