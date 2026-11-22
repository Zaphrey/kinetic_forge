import bpy

from . import operators, server
from .props import get_preferences


class KineticForgePanel(bpy.types.Panel):
    bl_idname = "OBJECT_PT_kinetic_forge"
    bl_space_type = "VIEW_3D"
    bl_region_type = "UI"
    bl_category = "Kinetic Forge"
    bl_label = "Kinetic Forge"

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return (context.object is not None)

    def draw_header(self, context: bpy.types.Context) -> None:
        layout = self.layout

    def draw(self, context: bpy.types.Context) -> None:
        layout = self.layout

        settings = context.scene.kinetic_forge

        box = layout.box()
        box.label(text="Fracture Mesh")
        # row = layout.row(text="asd")
        box.prop(settings, "seed_count", slider=True)
        box.prop(settings, "split_concave")
        box.operator("kinetic_forge.fracture", icon='MOD_EXPLODE')

        box = layout.box()
        box.label(text="Apply Rigid Body Constraints")
        box.prop(settings, "friction", slider=True)
        box.prop(settings, "bounciness", slider=True)
        box.prop(settings, "break_threshold", slider=True)
        box.prop(settings, "break_randomness", slider=True)
        box.prop(settings, "break_seed")
        box.prop(settings, "collision_margin", slider=True)
        box.prop(settings, "body_mass", slider=True)

        box.separator(type="LINE")

        # Each dropdown greys out while its checkbox is off, since Apply leaves that setting alone
        for toggle, setting in (
            ("use_body_type", "body_type"),
            ("use_collision_shape", "collision_shape"),
            ("use_constraint_type", "constraint_type"),
        ):
            col = box.column(align=True)
            col.prop(settings, toggle)
            row = col.row()
            row.active = getattr(settings, toggle)
            row.prop(settings, setting, text="")

        box.separator(type="LINE")

        box.prop(settings, "use_breaking")
        box.prop(settings, "start_deactivated")
        box.prop(settings, "disable_collisions")
        box.prop(settings, "connect_touching")

        box.operator("kinetic_forge.add_rigidbodies_to_selected", icon='MOD_EXPLODE')

        box = layout.box()
        box.label(text="Stress")
        box.prop(settings, "load_factor", slider=True)
        box.operator("kinetic_forge.stress", icon='PHYSICS')

        row = box.row(align=True)
        row.operator("kinetic_forge.visualize_stress", icon='COLOR')
        row.operator("kinetic_forge.clear_stress", text="", icon='X')

        box = layout.box()
        box.label(text="Export")

        # Read through the module, since the operator replaces the value as it goes
        progress = operators.bake_progress
        if progress:
            done, total = progress
            box.progress(factor=done / total if total else 0, type="BAR",
                         text=f"Baking frame {done} of {total} (Esc to cancel)")
        else:
            box.operator("kinetic_forge.bake_to_keyframes", icon='KEYFRAME')

        box.prop(settings, "reduce_tolerance", slider=True)
        box.operator("kinetic_forge.reduce_keyframes", icon='IPO_LINEAR')

        box.operator("kinetic_forge.copy_keyframes", icon='COPYDOWN')

        box.separator(type="LINE")

        preferences = get_preferences(context)
        if preferences:
            box.prop(preferences, "server_port")

        if server.last_error:
            box.label(text=server.last_error, icon='ERROR')
        elif server.current:
            box.label(text=f"Server running on port {server.current.port}", icon='CHECKMARK')
        else:
            box.label(text="Server stopped", icon='CANCEL')


        # box = layout.box()
        # box.label(text="Adjust Rigid Body Settings")
