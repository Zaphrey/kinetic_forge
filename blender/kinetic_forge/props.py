# pyright: reportInvalidTypeForm=false
import bpy

from . import server


def on_server_port_changed(self, context: bpy.types.Context) -> None:
    server.start_server(self.server_port)


# Saved with Blender's preferences rather than in each .blend, since there's one server per
# Blender session, and register() can't read scenes to find a port when it starts the server
class KineticForgePreferences(bpy.types.AddonPreferences):
    bl_idname = __package__

    server_port: bpy.props.IntProperty(
        name="Server Port",
        description="Port the Roblox plugin connects to on this computer",
        default=server.DEFAULT_PORT,
        min=1024,
        max=65535,
        update=on_server_port_changed,
    )

    def draw(self, context: bpy.types.Context) -> None:
        self.layout.prop(self, "server_port")

        if server.last_error:
            self.layout.label(text=server.last_error, icon='ERROR')


# None when the add-on wasn't enabled through Blender's preferences, e.g. when run_fracture.py
# imports it directly
def get_preferences(context: bpy.types.Context) -> KineticForgePreferences | None:
    addon = context.preferences.addons.get(__package__)
    return addon.preferences if addon else None


class KineticForgeSettings(bpy.types.PropertyGroup):
    friction: bpy.props.FloatProperty(name="Friction", default=0.5, min=0, soft_max=1)
    bounciness: bpy.props.FloatProperty(name="Bounciness", default=0, min=0, soft_max=1)
    seed_count: bpy.props.IntProperty(name="Cells", default=10, min=2, soft_max=100)
    break_threshold: bpy.props.FloatProperty(name="Breaking Threshold", default=0.1, min=0, soft_max=1)
    break_randomness: bpy.props.FloatProperty(
        name="Breaking Randomness",
        description="How much each constraint's breaking threshold can vary from the base value",
        default=0, min=0, max=1, subtype="FACTOR",
    )
    break_seed: bpy.props.IntProperty(
        name="Breaking Seed",
        description="Change to get a different random set of breaking thresholds",
        default=0, min=0,
    )
    disable_collisions: bpy.props.BoolProperty(name="Disable Collisions", default=False)
    collision_margin: bpy.props.FloatProperty(name="Collision Margin", default=0, soft_min=0, soft_max=1)
    body_mass: bpy.props.FloatProperty(name="Rigid Body Mass", default=1, min=0, soft_max=10)
    connect_touching: bpy.props.BoolProperty(name="Connect Touching Objects", default=True)
    use_breaking: bpy.props.BoolProperty(name="Use Breaking", default=True)
    body_type: bpy.props.EnumProperty(
        name="Body Type",
        items=[
            ("ACTIVE", "Dynamic", "Moved by the simulation"),
            ("PASSIVE", "Passive", "Stays put, but other bodies collide with it"),
        ],
        default="ACTIVE",
    )
    collision_shape: bpy.props.EnumProperty(
        name="Collision Shape",
        items=[
            ("CONVEX_HULL", "Convex Hull", "Tight convex wrap around the mesh"),
            ("MESH", "Mesh", "Exact mesh surface (slowest)"),
            ("BOX", "Box", "Bounding box"),
            ("SPHERE", "Sphere", "Bounding sphere"),
            ("CAPSULE", "Capsule", "Bounding capsule"),
            ("CYLINDER", "Cylinder", "Bounding cylinder"),
            ("CONE", "Cone", "Bounding cone"),
            ("COMPOUND", "Compound", "Combine child shapes"),
        ],
        default="CONVEX_HULL",
    )
    constraint_type: bpy.props.EnumProperty(
        name="Constraint Type",
        items=[
            ("FIXED", "Fixed", "Glue pieces together"),
            ("POINT", "Point", "Pieces pivot freely around the contact point"),
            ("HINGE", "Hinge", "Pieces rotate around one axis"),
            ("SLIDER", "Slider", "Pieces slide along one axis"),
            ("PISTON", "Piston", "Pieces slide along and rotate around one axis"),
            ("GENERIC", "Generic", "Lock or limit each axis individually"),
            ("GENERIC_SPRING", "Generic Spring", "Like Generic, with springs"),
        ],
        default="FIXED",
    )

    # keyframes: bpy.props.StringProperty(name="Keyframes", default=True)
