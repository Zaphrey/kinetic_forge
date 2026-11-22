# Run from Blender's Text Editor (Alt+P) with the object to check selected in Object Mode.
# Reports anything that stops the mesh being a clean closed solid, which Cell Fracture needs.
# Every number should be 0. Set REMOVE_INNER_FACES to True to also delete faces inside the solid.
import bmesh
import bpy

REMOVE_INNER_FACES = False

obj = bpy.context.object
if obj is None or obj.type != "MESH":
    raise RuntimeError("Select a mesh object first")

if obj.mode != "OBJECT":
    bpy.ops.object.mode_set(mode="OBJECT")

mesh = obj.data
bm = bmesh.new()
bm.from_mesh(mesh)


def report(label: str) -> None:
    open_edges = sum(1 for e in bm.edges if len(e.link_faces) == 1)    # holes in the surface
    inner_edges = sum(1 for e in bm.edges if len(e.link_faces) > 2)    # walls inside the solid
    loose_edges = sum(1 for e in bm.edges if not e.link_faces)
    loose_verts = sum(1 for v in bm.verts if not v.link_edges)
    duplicates = len(bmesh.ops.find_doubles(bm, verts=bm.verts[:], dist=1e-4)["targetmap"])
    print(f"{obj.name} {label}: open {open_edges}, inner {inner_edges}, loose edges {loose_edges}, "
          f"loose verts {loose_verts}, duplicate verts {duplicates}", flush=True)


try:
    report("as is")

    if REMOVE_INNER_FACES:
        # A face inside the solid has every edge shared by 3 or more faces
        inner = [f for f in bm.faces if all(len(e.link_faces) > 2 for e in f.edges)]
        bmesh.ops.delete(bm, geom=inner, context="FACES")
        bm.to_mesh(mesh)
        mesh.update()
        print(f"deleted {len(inner)} inner faces")
        report("after")
finally:
    bm.free()
