import colorsys
import time

import bpy

from .export_keyframes import has_keyframes, keyframes_to_json
from .fracture import CONCAVE_PROPERTY, CellFractureMissing, fracture
from .keyframes import get_transform_curves, reduce_keyframes, write_transform_keys
from .physics import apply_rigid_bodies_to_selected, remove_ghost_bodies, remove_collision_insets, get_break_thresholds, get_constraint_thresholds, get_physics_step, get_piece_stress, get_touching_pieces, solve_loads


STRESS_PROPERTY = "kf_stress"
UNSUPPORTED_COLOR = (1.0, 0.0, 1.0, 1.0)  # magenta, so floating pieces stand out from the ramp

# How long each step of the bake may run before handing back to Blender to redraw, in seconds
BAKE_STEP_TIME = 1 / 30

# Input passed on to Blender while baking: moving the mouse and the viewport. Everything else
# (clicks, keys) is held back, so the scene can't be edited or played mid-bake
BAKE_PASSTHROUGH_EVENTS = {
    "MOUSEMOVE", "INBETWEEN_MOUSEMOVE", "MIDDLEMOUSE", "WHEELUPMOUSE", "WHEELDOWNMOUSE",
    "TRACKPADPAN", "TRACKPADZOOM", "MOUSEROTATE", "MOUSESMARTZOOM", "NDOF_MOTION",
}

# How far the bake running in the UI has got, as (frames done, frames in total), for the panel's
# progress bar. None while nothing is baking
bake_progress: tuple[int, int] | None = None


def stress_color(t: float) -> tuple[float, float, float, float]:
    # 0 = blue (relaxed) through green and yellow to 1 = red (most stressed)
    hue = (1 - min(max(t, 0), 1)) * 2 / 3
    return (*colorsys.hsv_to_rgb(hue, 1, 1), 1.0)


def show_object_colors(context: bpy.types.Context) -> None:
    # Object colors only show in Solid shading with the color type set to Object
    for area in context.screen.areas:
        if area.type == "VIEW_3D":
            area.spaces.active.shading.color_type = "OBJECT"


def rewind_simulation(context: bpy.types.Context) -> None:
    # Changing rigid bodies or constraints after the simulation has run past its
    # first frame can crash Blender, so always restart it from the beginning
    context.scene.frame_set(context.scene.frame_start)


class KINETIC_FORGE_OT_fracture(bpy.types.Operator):
    bl_idname = "kinetic_forge.fracture"
    bl_label = "Fracture"
    bl_description = "Fracture the selected meshes into connected rigid body pieces"
    bl_options = {"REGISTER", "UNDO"}

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return context.mode == "OBJECT" and any(o.type == "MESH" for o in context.selected_objects)

    def execute(self, context: bpy.types.Context) -> set[str]:
        rewind_simulation(context)
        settings = context.scene.kinetic_forge
        targets = list(context.selected_objects)

        try:
            cell_collection = fracture(targets, settings.seed_count, settings.friction, settings.bounciness, settings.split_concave)
        except CellFractureMissing as error:
            self.report({"ERROR"}, str(error))
            return {"CANCELLED"}

        if cell_collection is None:
            self.report({"WARNING"}, "No mesh objects selected")
            return {"CANCELLED"}

        # Count only the pieces, not the constraint empties in the same collection
        # all_objects includes the pieces inside each part's child collection
        pieces = [o for o in cell_collection.all_objects if o.type == "MESH"]
        concave = [o for o in pieces if CONCAVE_PROPERTY in o]

        if concave:
            # A warning, since these can blow the simulation up on the first frame
            self.report({"WARNING"}, f"Fractured into {len(pieces)} pieces, {len(concave)} still concave "
                                     f"(marked with the '{CONCAVE_PROPERTY}' property)")
        else:
            self.report({"INFO"}, f"Fractured into {len(pieces)} pieces")
        return {"FINISHED"}


class KINETIC_FORGE_OT_add_rigidbodies_to_selected(bpy.types.Operator):
    bl_idname = "kinetic_forge.add_rigidbodies_to_selected"
    bl_label = "Apply"
    bl_description = "Creates or applies rigid body objects to all selected meshes"
    bl_options = {"REGISTER", "UNDO"}

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return context.mode == "OBJECT" and any(o.type == "MESH" for o in context.selected_objects)

    def execute(self, context: bpy.types.Context) -> set[str]:
        rewind_simulation(context)
        settings = context.scene.kinetic_forge

        copy_from = None
        if settings.copy_from_active:
            copy_from = context.active_object
            if copy_from is None or copy_from.rigid_body is None:
                self.report({"ERROR"}, "Copy From Active is on, but the active object has no rigid body to copy")
                return {"CANCELLED"}

        # Before anything else, so new pieces aren't built on top of invisible old ones
        ghosts = remove_ghost_bodies(context.scene)

        meshes = apply_rigid_bodies_to_selected(
            settings.friction, 
            settings.bounciness, 
            settings.break_threshold, 
            settings.disable_collisions, 
            settings.collision_margin, 
            settings.connect_touching, 
            settings.body_mass, 
            # None leaves that setting as it is on each piece or bond
            settings.collision_shape if settings.use_collision_shape else None,
            settings.use_breaking,
            constraint_type=settings.constraint_type if settings.use_constraint_type else None,
            break_randomness=settings.break_randomness,
            break_seed=settings.break_seed,
            body_type=settings.body_type if settings.use_body_type else None,
            start_deactivated=settings.start_deactivated,
            copy_from=copy_from,
            update_bonds=settings.update_bonds,
            linear_damping=settings.linear_damping,
            angular_damping=settings.angular_damping,
        )

        if not meshes:
            self.report({"WARNING"}, "No mesh objects selected")
            return {"CANCELLED"}

        message = f"Applied to {len(meshes)} objects."
        if ghosts:
            message += f" Took {ghosts} leftover rigid bodies and constraints that weren't in the scene out of the simulation."
        self.report({"INFO"}, message)
        return {"FINISHED"}


class KINETIC_FORGE_OT_stress(bpy.types.Operator):
    bl_idname = "kinetic_forge.stress"
    bl_label = "Balance Load"
    bl_description = ("Set each selected piece's constraint breaking thresholds from the weight that bond holds up: "
                      "contact area times Breaking Threshold, plus the bond's load times Load Factor. "
                      "Bonds carrying the structure get stronger, so it can stand until something hits it")

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return sum(o.type == "MESH" for o in context.selected_objects) > 1

    def execute(self, context: bpy.types.Context):
        # Measure the pieces in their starting positions, not wherever the simulation left them
        rewind_simulation(context)

        # Only meshes carry load. Bond empties, curves and anything else selected have no surface
        # to touch, so they're left out
        pieces = [o for o in context.selected_objects if o.type == "MESH"]

        touching = get_touching_pieces(pieces)

        if not touching:
            self.report({"WARNING"}, "None of the selected meshes are touching")
            return {"CANCELLED"}

        contact_map = {}

        for contact in touching:
            contact_map.setdefault((contact[0], contact[1]), contact[2])

        loads, unsupported = solve_loads(contact_map)
        thresholds = get_break_thresholds(contact_map, loads, context.scene.kinetic_forge.break_threshold, context.scene.kinetic_forge.load_factor, minimum=context.scene.kinetic_forge.break_threshold)

        # Debug: compare the two parts of each threshold
        strength = context.scene.kinetic_forge.break_threshold
        area_terms = []
        load_terms = []
        for (a, b), contact in contact_map.items():
            area_term = contact.area * strength
            load_term = loads.get(frozenset((a, b)), 0) * context.scene.kinetic_forge.load_factor
            area_terms.append(area_term)
            load_terms.append(load_term)

        if not context.scene.rigidbody_world:
            bpy.ops.rigidbody.world_add()

        for constraint in context.scene.rigidbody_world.constraints.objects:
            c = constraint.rigid_body_constraint
            if c is None:
                continue

            key = frozenset((c.object1, c.object2))
            if key in thresholds:
                c.use_breaking = True
                c.breaking_threshold = thresholds[key]

        return { "FINISHED" }


class KINETIC_FORGE_OT_visualize_stress(bpy.types.Operator):
    bl_idname = "kinetic_forge.visualize_stress"
    bl_label = "Visualize Stress"
    bl_description = "Color the selected pieces by how close their resting load comes to their constraints' breaking thresholds, blue (low) to red (high). Unsupported pieces turn magenta"
    bl_options = {"REGISTER", "UNDO"}

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return (context.mode == "OBJECT" and context.scene.rigidbody_world is not None
                and sum(o.type == "MESH" for o in context.selected_objects) > 1)

    def execute(self, context: bpy.types.Context) -> set[str]:
        # Measure the pieces in their starting positions, not wherever the simulation left them
        rewind_simulation(context)
        scene = context.scene
        pieces = [o for o in context.selected_objects if o.type == "MESH"]

        contacts = {(a, b): contact for a, b, contact in get_touching_pieces(pieces)}

        if not contacts:
            self.report({"WARNING"}, "None of the selected pieces are touching")
            return {"CANCELLED"}

        # Only bonds between selected pieces, so other structures in the scene don't set the peak
        selected = set(pieces)
        thresholds = {key: value for key, value in get_constraint_thresholds(scene).items() if key <= selected}

        if not thresholds:
            self.report({"WARNING"}, "No breakable constraints found. Apply rigid bodies with breaking on first")
            return {"CANCELLED"}

        loads, unsupported = solve_loads(contacts)
        stress = get_piece_stress(loads, thresholds, get_physics_step(scene))

        # Scale to the most stressed piece so the whole ramp gets used. The raw value is kept
        # on each piece, so pieces can still be compared between runs
        peak = max(stress.values(), default=0) or 1
        unsupported = set(unsupported)

        for piece in pieces:
            if piece in unsupported:
                piece.color = UNSUPPORTED_COLOR
                piece[STRESS_PROPERTY] = -1.0
            else:
                value = stress.get(piece, 0)
                piece.color = stress_color(value / peak)
                piece[STRESS_PROPERTY] = value

        show_object_colors(context)

        most = max(stress, key=stress.get, default=None)
        message = f"Peak stress {peak:.3f} on {most.name}" if most else "No loads found"
        overloaded = sum(value >= 1 for value in stress.values())
        if overloaded:
            message += f", {overloaded} pieces break under their own weight"
        if unsupported:
            message += f", {len(unsupported)} unsupported"
        self.report({"INFO"}, message)
        return {"FINISHED"}


class KINETIC_FORGE_OT_clear_stress(bpy.types.Operator):
    bl_idname = "kinetic_forge.clear_stress"
    bl_label = "Clear Stress"
    bl_description = "Remove the stress colors from every piece in the scene"
    bl_options = {"REGISTER", "UNDO"}

    def execute(self, context: bpy.types.Context) -> set[str]:
        cleared = 0

        for obj in context.scene.objects:
            if STRESS_PROPERTY in obj:
                del obj[STRESS_PROPERTY]
                obj.color = (1.0, 1.0, 1.0, 1.0)
                cleared += 1

        self.report({"INFO"}, f"Cleared {cleared} pieces")
        return {"FINISHED"}


class KINETIC_FORGE_OT_bake_to_keyframes(bpy.types.Operator):
    bl_idname = "kinetic_forge.bake_to_keyframes"
    bl_label = "Bake to Keyframes"
    bl_description = ("Bake the rigid body simulation of every rigid body in the scene into keyframes. "
                      "Blender stays responsive while it runs, and Esc cancels it")
    bl_options = {"REGISTER", "UNDO"}

    @staticmethod
    def scene_rigid_bodies(context: bpy.types.Context) -> list[bpy.types.Object]:
        # Hidden objects aren't simulated in the view layer, so they're left out like Blender's bake does
        return [o for o in context.scene.objects if o.rigid_body and o.visible_get()]

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return context.mode == "OBJECT" and bake_progress is None and bool(cls.scene_rigid_bodies(context))

    # Run from a script (bpy.ops....()): bakes everything in one go, freezing like any other operator
    def execute(self, context: bpy.types.Context) -> set[str]:
        self.start(context)

        while not self.step(context):
            pass

        return self.finish(context)

    # Run from the UI: bakes a few frames at a time from a timer, so Blender redraws in between
    def invoke(self, context: bpy.types.Context, event: bpy.types.Event) -> set[str]:
        global bake_progress

        self.start(context)
        bake_progress = (0, len(self.frames))

        window_manager = context.window_manager
        self.timer = window_manager.event_timer_add(0.001, window=context.window)
        window_manager.modal_handler_add(self)

        # A busy cursor while it runs. Blender's numbered progress cursor (progress_update) only
        # stays up while the UI is frozen, so it would be reset as soon as Blender redraws
        context.window.cursor_modal_set("WAIT")

        self.show_progress(context)
        return {"RUNNING_MODAL"}

    def modal(self, context: bpy.types.Context, event: bpy.types.Event) -> set[str]:
        if event.type == "ESC":
            self.stop_ui(context)
            rewind_simulation(context)
            self.report({"WARNING"}, f"Bake cancelled after {self.index} of {len(self.frames)} frames")
            return {"CANCELLED"}

        # Events don't say which timer sent them, so another add-on's timer can also step the bake.
        # That's harmless: each step is capped at BAKE_STEP_TIME either way
        if event.type != "TIMER":
            # The viewport can still be moved around, so Blender doesn't look frozen. Clicks and
            # keys are blocked, so nothing can change the scene halfway through the bake
            if event.type in BAKE_PASSTHROUGH_EVENTS:
                return {"PASS_THROUGH"}

            return {"RUNNING_MODAL"}

        try:
            # Every frame is simulated, and the last step showed that keys are being written
            if self.index >= len(self.frames):
                self.stop_ui(context)
                return self.finish(context)

            step_end = time.perf_counter() + BAKE_STEP_TIME
            done = self.step(context)

            # As many frames as fit in the step, but always at least one
            while not done and time.perf_counter() < step_end:
                done = self.step(context)

            self.show_progress(context)

            if done:
                # Writing the keys runs in one go, so it gets a step of its own and this message
                # is drawn before it starts rather than after it's finished
                context.workspace.status_text_set(
                    f"Writing keyframes for {len(self.bodies)} rigid bodies..."
                )

            return {"RUNNING_MODAL"}
        except Exception:
            self.stop_ui(context)
            raise

    def start(self, context: bpy.types.Context) -> None:
        rewind_simulation(context)
        scene = context.scene

        # The timeline's active range: the preview range when it's on, otherwise Start to End
        if scene.use_preview_range:
            frame_start, frame_end = scene.frame_preview_start, scene.frame_preview_end
        else:
            frame_start, frame_end = scene.frame_start, scene.frame_end

        self.bodies = self.scene_rigid_bodies(context)
        self.frames = list(range(frame_start, frame_end + 1))
        # Each body's world matrix on every frame baked so far, in the same order as self.bodies
        self.matrices = [[] for _ in self.bodies]
        self.index = 0

    def step(self, context: bpy.types.Context) -> bool:
        """Simulates the next frame and records where every body is. Returns True once every frame is done."""
        # The simulation only advances one frame at a time, so frames have to be set in order
        context.scene.frame_set(self.frames[self.index])

        for matrices, obj in zip(self.matrices, self.bodies):
            matrices.append(obj.matrix_world.copy())

        self.index += 1
        return self.index >= len(self.frames)

    def finish(self, context: bpy.types.Context) -> set[str]:
        keys = 0

        for obj, matrices in zip(self.bodies, self.matrices):
            keys += write_transform_keys(obj, self.frames, matrices)

        # Like Blender's bake: the bodies are now animated by their keys, so they come out of the
        # simulation, which would otherwise keep moving them instead
        with context.temp_override(selected_objects=self.bodies, selected_editable_objects=self.bodies,
                                   active_object=self.bodies[0], object=self.bodies[0]):
            bpy.ops.rigidbody.objects_remove()

        # Out of the simulation, so they no longer need their collision shapes pulled in
        remove_collision_insets(self.bodies)

        context.scene.frame_set(self.frames[0])

        self.report({"INFO"}, f"Baked {len(self.bodies)} rigid bodies, frames {self.frames[0]}-{self.frames[-1]}, "
                              f"{keys} keyframes")
        return {"FINISHED"}

    def show_progress(self, context: bpy.types.Context) -> None:
        global bake_progress

        total = len(self.frames)
        bake_progress = (self.index, total)

        context.workspace.status_text_set(
            f"Baking frame {self.index} of {total} ({self.index / total:.0%}) - Esc to cancel"
        )

        # The panel only redraws by itself when the mouse moves over it
        for area in context.screen.areas:
            if area.type == "VIEW_3D":
                area.tag_redraw()

    def stop_ui(self, context: bpy.types.Context) -> None:
        global bake_progress

        bake_progress = None
        window_manager = context.window_manager
        window_manager.event_timer_remove(self.timer)
        context.window.cursor_modal_restore()
        context.workspace.status_text_set(None)

        for area in context.screen.areas:
            if area.type == "VIEW_3D":
                area.tag_redraw()


class KINETIC_FORGE_OT_reduce_keyframes(bpy.types.Operator):
    bl_idname = "kinetic_forge.reduce_keyframes"
    bl_label = "Reduce Keyframes"
    bl_description = ("Remove the selected meshes' location and rotation keyframes wherever the motion is close enough "
                      "to a straight line between the keyframes either side, within the reduction tolerance")
    bl_options = {"REGISTER", "UNDO"}

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return context.mode == "OBJECT" and any(get_transform_curves(o) for o in context.selected_objects)

    def execute(self, context: bpy.types.Context) -> set[str]:
        tolerance = context.scene.kinetic_forge.reduce_tolerance
        removed, total = reduce_keyframes(list(context.selected_objects), tolerance)

        if total == 0:
            self.report({"WARNING"}, "None of the selected meshes have location or rotation keyframes")
            return {"CANCELLED"}

        self.report({"INFO"}, f"Removed {removed} of {total} keyframes ({removed / total:.0%})")
        return {"FINISHED"}


class KINETIC_FORGE_OT_copy_keyframes(bpy.types.Operator):
    bl_idname = "kinetic_forge.copy_keyframes"
    bl_label = "Copy Keyframes"
    bl_description = "Copy every animated mesh's keyframes to the clipboard, ready to paste into the Roblox plugin"

    @classmethod
    def poll(cls, context: bpy.types.Context) -> bool:
        return has_keyframes(context.scene)

    def execute(self, context: bpy.types.Context) -> set[str]:
        context.window_manager.clipboard = keyframes_to_json(context.scene)
        self.report({"INFO"}, "Copied keyframes to the clipboard")
        return {"FINISHED"}
