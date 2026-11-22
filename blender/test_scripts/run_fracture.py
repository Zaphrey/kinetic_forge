import os
import sys
from typing import Callable

import bpy
from bpy_extras import anim_utils
import numpy as np

SRC_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CELL_COUNT = 50

if SRC_DIR not in sys.path:
    sys.path.insert(0, SRC_DIR)

# Blender keeps modules cached between runs, so drop them to pick up edits
for name in list(sys.modules):
    if name == "kinetic_forge" or name.startswith("kinetic_forge."):
        del sys.modules[name]

import kinetic_forge
from kinetic_forge.export_keyframes import keyframes_to_json
from kinetic_forge.keyframes import reduce_keyframes

def reset_scene() -> None:
    if bpy.context.object and bpy.context.object.mode != 'OBJECT':
        bpy.ops.object.mode_set(mode='OBJECT')

    collections_to_remove = [collection.id_data for collection in bpy.data.collections if collection.name.startswith("kinetic_forge")]

    # Delete the pieces too. Removing only the collections leaves the pieces in the rigid body
    # world, invisible but still simulated, and the next fracture gets thrown out of them
    objects_to_remove = {obj for collection in collections_to_remove for obj in collection.all_objects}
    child_collections = {child for collection in collections_to_remove for child in collection.children_recursive}

    bpy.data.batch_remove(list(objects_to_remove) + list(child_collections | set(collections_to_remove)))

kinetic_forge.register()
