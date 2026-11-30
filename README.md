# Kinetic Forge

A Blender → Roblox pipeline for baked, deterministic rigid-body destruction. No manual rigging required.

The destruction is simulated in Blender, so it plays back the same way every time instead of depending on physics at runtime. Kinetic Forge fractures meshes into pieces and connects them with breakable rigid body constraints, so they hold together until something hits them hard enough.

It has two halves:

- **A Blender add-on** fractures meshes, sets up the rigid bodies, runs the simulation and bakes it to keyframes. It also runs a small local server the Roblox plugin syncs the keyframes from.
- **A Roblox Studio plugin** rigs the imported pieces with a skeleton, turns the synced keyframes into a `CurveAnimation`, previews it, and uploads it to Roblox.

New to Kinetic Forge? Download it from the [Releases page](https://github.com/Zaphrey/kinetic_forge/releases/latest), [install it](#installing), [try the demo scene](#try-the-demo-scene), then follow [Your first destruction](#your-first-destruction).

## Requirements

| Requirement | Used for | How to get it |
|---|---|---|
| [Blender](https://www.blender.org/) 4.4 or newer | Running the add-on. Baking and exporting keyframes use Blender 4.4's slotted actions | blender.org |
| **Cell Fracture**, a free Blender add-on | Cutting meshes into pieces. Kinetic Forge's **Fracture** button runs it | Installed from inside Blender, see [Installing](#blender-add-on) |
| [Roblox Studio](https://create.roblox.com/) | Running the Roblox plugin, which rigs the pieces and turns the keyframes into an animation | create.roblox.com |
| [Roblox Blender plugin](https://github.com/Roblox/roblox-blender-plugin) (optional) | Uploading the pieces from Blender straight to Roblox | See [Getting the pieces into Studio](#getting-the-pieces-into-studio). Exporting an FBX works without it |
| [Python](https://www.python.org/) 3.10 or newer (optional) | Building the Roblox plugin yourself instead of downloading it | python.org |

Also used, with nothing to install: [Trove](https://github.com/Sleitnick/RbxUtil/tree/main/modules/trove) by Stephen Leitnick (included in the plugin) and NumPy (comes with Blender).

## Installing

**Start at the [Releases page](https://github.com/Zaphrey/kinetic_forge/releases/latest).** Download the files from the latest release there: `kinetic_forge.zip` for Blender and `KineticForge.rbxmx` for Roblox Studio, plus the demo files if you want to [try the demo scene](#try-the-demo-scene). You don't need to clone or download the repo itself.

### Blender add-on

1. Download `kinetic_forge.zip` from the [Releases page](https://github.com/Zaphrey/kinetic_forge/releases/latest). Don't unzip it. To build it yourself instead, see [Building the release files](#building-the-release-files).
2. In Blender, open **Edit > Preferences**, then:
   1. Under **System > Network**, tick **Allow Online Access**. **Get Extensions** needs it to download Cell Fracture.
   2. Install **Cell Fracture**. It's a free Blender add-on, separate from Kinetic Forge, which does the actual cutting when you click **Fracture**. Under **Get Extensions**, search for "Cell Fracture" and click **Install**.
   3. Under **Add-ons**, click the **⌄** menu at the top right, choose **Install from Disk...**, pick `kinetic_forge.zip`, and click **Install from Disk**.
   4. Still under **Add-ons**, make sure both **Cell Fracture** and **Kinetic Forge** are ticked.
3. Open the panel. In the 3D viewport, select an object so there's an active object, since the panel only shows when there is one. The active object has a **light orange** outline. Other selected objects have a **darker orange** outline: they're selected, but not active. Clicking an object makes it the only selected one and the active one, and **Shift**-clicking adds to the selection and makes that object active. Press **N** to open the sidebar if it's hidden, and click the **Kinetic Forge** tab on its right edge.
4. (Optional) Hide the constraint empties. Each bond is an empty, so a fractured mesh can fill the viewport with them. To hide them, open the **Overlays** dropdown (the arrow next to the two overlapping circles, at the viewport's top right) and, under **Objects**, untick **Extras** and **Relationship Lines**. Or press **Shift + Alt + Z** to turn all viewport overlays off and on, which also hides the grid and other guides.

### Roblox plugin

1. Download `KineticForge.rbxmx` from the [Releases page](https://github.com/Zaphrey/kinetic_forge/releases/latest).
2. Put it in Studio's local plugins folder. In Studio, open the **Plugins** tab and click **Plugins Folder**, or paste `%LOCALAPPDATA%\Roblox\Plugins` into File Explorer's address bar.
3. Make sure it's the only Kinetic Forge file in that folder. An older copy, such as `KineticForge.rbxm`, would load as a second plugin, so delete it.
4. Open Roblox Studio, or restart it if it was open. Kinetic Forge appears in the **Plugins** tab.
5. To upload animations, turn on **File > Beta Features > CreateAssetAsync Luau API** and restart Studio. Everything else works without it.

> **Required in every place you use Kinetic Forge in:** open **File > Experience Settings > Security**, turn on **Allow HTTP Requests**, and click **Save**. The plugin gets the keyframes from Blender over HTTP, so **Connect to Server** fails without it.

To update the plugin, download the new `KineticForge.rbxmx` and replace the old one.

**Building it yourself instead:** with [Python](https://www.python.org/) 3.10 or newer, get the repo (clone it, or download it as a `.zip` from GitHub and unzip it) and run this from the repo root:

```powershell
python tools/build_plugin.py
```

It writes `KineticForge.rbxmx` straight into the plugins folder, so steps 1 and 2 aren't needed. In VS Code, **Ctrl + Shift + B** runs the same build.

## Try the demo scene

There are two demo scenes and a model to go with them, made with Kinetic Forge. Download them from the [Releases page](https://github.com/Zaphrey/kinetic_forge/releases/latest), next to the add-on and plugin. They're also in the repo's root folder.

- **`UNBAKED_SCENE.blend`**: fractured and set up, with the physics not baked yet. Use it to try simulating and baking.
- **`BAKED_SCENE.blend`**: the same scene already baked to keyframes. Use it to go straight to Roblox Studio.
- **`DemoModel.rbxm`**: the scene's pieces as a Roblox model, so you don't have to export and import them yourself.

To see it play:

1. Open `UNBAKED_SCENE.blend` in Blender, with the add-on installed.
2. Press **Space** to play the simulation and watch it break. Press **Space** again to stop, and **Shift + Left Arrow** to go back to the first frame.
3. Open the **Kinetic Forge** tab (press **N**) and, in the **Export** box, click **Bake to Keyframes**. Wait for the progress bar to finish.

Or skip those steps and open `BAKED_SCENE.blend`.

Then take it into Studio, keeping Blender open with the baked scene:

4. In Studio, open a place. In the **Explorer**, right-click **Workspace**, choose **Insert from File**, and pick `DemoModel.rbxm`. You can also drag the file into the viewport.
5. Follow [Your first destruction](#your-first-destruction) from step 9, selecting the inserted model wherever it says to select the imported one.

Two kinds of warning are expected on the demo, and neither means it failed:

- **Sync Keyframes** shows six `Missing Joint` warnings. They're for baked objects that aren't pieces of the model, like the ground.
- **Apply Keyframes** prints `14 parts turn too fast between frames…` in the Output window. See [Troubleshooting](#troubleshooting). The animation still plays.

Apply Keyframes takes a few seconds on the demo, so wait for the preview to start rather than clicking again.

## Your first destruction

This takes a cube from Blender to an uploaded Roblox animation. It drops the cube onto the ground so it breaks.

**In Blender:**

1. **Start a scene.** Open a new **General** file. It comes with a cube. In the **Timeline** at the bottom, set **End** to `120`, so the simulation and bake cover 5 seconds rather than the default 250 frames.
2. **Raise the cube.** Select it, press **G**, then **Z**, type `3`, and press **Enter**. It now sits 3 m up, so it has something to fall from.
3. **Add the ground.** Choose **Add > Mesh > Plane**, then press **S**, type `10`, and press **Enter** to make it 10 times bigger.
4. **Make the ground solid.** With the plane selected, open the **Kinetic Forge** tab (press **N**). In the **Apply Rigid Body Constraints** box, tick **Body Type**, set it to **Passive**, and click **Apply**. Then set **Body Type** back to **Dynamic** for the next steps.
5. **Fracture the cube.** Select the cube, set **Cells** to `50` in the **Fracture Mesh** box, and click **Fracture**. The pieces go into a new collection whose name starts with `kinetic_forge`.
6. **Set how strong it is.** Select all the pieces: in the Outliner, right-click the `kinetic_forge` collection and choose **Select Objects**. Click **Apply** with the default settings. This connects touching pieces with breakable bonds. A lower **Breaking Threshold** makes it break more easily, and you can click **Apply** again after changing it.
7. **Simulate and bake.** Press **Shift + Left Arrow** to go to the first frame, then **Space** to watch it fall and break. When you're happy with it, stop the playback and click **Bake to Keyframes** in the **Export** box. Wait for the progress bar to finish.
8. **Get the pieces into Studio.** Go to the first frame (**Shift + Left Arrow**), then export the pieces as an FBX and import them into Studio, following [Exporting an FBX and importing it in Studio](#exporting-an-fbx-and-importing-it-in-studio). Keep Blender open: the Roblox plugin reads the keyframes from it.

**In Roblox Studio:**

9. **Open the plugin.** In the **Plugins** tab, click **Kinetic Forge**.
10. **Rig the model.** In the Explorer, select the imported model that holds the pieces, then click **Generate Skeleton**.
11. **Connect to Blender.** First, **turn on HTTP requests for this place**: open **File > Experience Settings > Security**, turn on **Allow HTTP Requests**, and click **Save**. The plugin reaches Blender over HTTP, so it can't connect without this, and it has to be turned on in every place you use Kinetic Forge in. Then leave the port at `8080`, the same as Blender's **Export** box shows, and click **Connect to Server**. If Studio asks whether Kinetic Forge may make HTTP requests to `localhost` or `127.0.0.1`, allow it.
12. **Get the keyframes.** Click **Sync Keyframes**. A warning like `Missing Joint: Plane` is expected here: the ground was baked too, but it isn't part of the model.
13. **Make the animation.** With the model still selected, click **Apply Keyframes**. It can take a few seconds on a scene with many pieces, so wait for it rather than clicking again. The preview then starts playing on the model.
14. **Check it.** Use the player to play, pause, step through or scrub the animation.
15. **Upload it.** This needs the beta feature from [Installing](#roblox-plugin), step 5. Type a name and click **Upload Animation**. The new animation appears in the **Animations** list with its id. Copy the id for the next part.

Then [play it in a game](#playing-it-in-a-game).

## Using it

A reference for every part of the add-on and the plugin.

### In Blender

The panel is in the 3D viewport's sidebar (press **N**), under the **Kinetic Forge** tab. It only shows while an object is active, so select one first.

**Active and selected objects:** the active object has a **light orange** outline, and other selected objects have a **darker orange** one. Most buttons act on every selected object, but some read the active one. For example, **Copy From Active** copies the active object's rigid body settings to the rest of the selection. To change which object is active without losing the selection, **Shift**-click it once if it's already selected (it turns light orange).

1. **Fracture:** select one or more meshes, set **Cells**, and click **Fracture**.
2. **Apply:** select the pieces, set **Friction**, **Bounciness**, **Breaking Threshold** and the other rigid body settings, and click **Apply**. This gives the pieces rigid bodies and connects touching pieces with breakable constraints. Click **Apply** again to change the settings later.
3. **Stress (optional):** with the pieces selected, click **Balance Load** to set each bond's breaking threshold from its contact area and the weight it holds up, scaled by **Load Factor**. **Visualize Stress** colours the pieces from blue (low) to red (close to breaking).
4. **Simulate:** play the animation to check the result.
5. **Bake to Keyframes:** bakes every rigid body in the scene into keyframes. Blender stays responsive, the progress shows in the **Export** box, and **Esc** cancels it.
6. **Reduce Keyframes (optional):** select the baked pieces and click it once to remove keys the motion doesn't need. **Reduction Tolerance** sets how far the motion may drift. Running it again on an already-reduced bake adds up error, so re-bake instead.

**Fracture** and **Apply** move the timeline back to the start frame, since changing rigid bodies partway through a simulation can crash Blender.

The **Export** box shows whether the add-on's keyframe server is running, and on which port. Change the port in the add-on's preferences if 8080 is taken.

### In Roblox Studio

Open the plugin from the **Plugins** tab.

1. **Generate Skeleton:** select the model holding the pieces and click **Generate Skeleton**. It anchors a root part and connects each piece to it, so the pieces can be animated.
2. **Connect:** **this needs HTTP requests turned on for the place.** Open **File > Experience Settings > Security**, turn on **Allow HTTP Requests**, and click **Save**. Do this once in every place you use Kinetic Forge in. Then, with Blender open, enter the port shown in Blender's **Export** box (8080 by default) and click **Connect to Server**. If Studio asks whether Kinetic Forge may make HTTP requests to `localhost` or `127.0.0.1`, allow it.
3. **Sync Keyframes:** fetches the baked keyframes from Blender. Any warnings about the data show below it.
4. **Apply Keyframes:** with the rigged model selected, click **Apply Keyframes**. The plugin fits the data to the model and builds a preview animation. The Output window reports the fit and the furthest any piece starts from where the data puts it.
5. **Preview:** play, pause, step, scrub or loop the animation with the player. The bar under the scrubber shows how much is moving at each point.
6. **Upload:** enter a name and click **Upload Animation**. If an animation with that name already exists, it's overwritten, and a warning says so first. Uploaded animations appear in the **Animations** list with their ids, newest first. Click one to preview it on the selected rig.

Disconnecting, uploading or picking another animation clears the synced keyframes. Sync again to get them back.

## Playing it in a game

The uploaded animation plays on the rigged model through its **Animator**. Put this in a **Script** in **ServerScriptService**, changing the model's path and the animation id to yours:

```lua
local RunService = game:GetService("RunService")

local model = workspace.MyDestruction -- the model you ran Generate Skeleton on
local ANIMATION_ID = "rbxassetid://0000000000" -- the id from the plugin's Animations list

local animator = model:WaitForChild("AnimationController"):WaitForChild("Animator")
local animation = Instance.new("Animation")
animation.AnimationId = ANIMATION_ID
local track = animator:LoadAnimation(animation)

-- A track that ends lets go of the pose and the pieces jump back together. So it loops,
-- and is paused just before the end, which holds the pieces where they landed
track.Looped = true
track:Play(0)

local connection
connection = RunService.Heartbeat:Connect(function(dt)
	if track.Length > 0 and track.TimePosition + dt >= track.Length then
		track:AdjustSpeed(0)
		track.TimePosition = track.Length - 0.001
		connection:Disconnect()
	end
end)
```

To trigger it later, for example when a player touches something, move everything from `track.Looped = true` down into that event.

The animation only plays in experiences owned by the same account or group it was uploaded to.

## Troubleshooting

- **Connect to Server fails:** the Output window says why.
  - **Couldn't reach Blender:** Blender has to be open with the add-on enabled. Check that Blender's **Export** box says "Server running on port …" and that the plugin uses the same port.
  - **Not allowed to make HTTP requests:** turn on **File > Experience Settings > Security > Allow HTTP Requests** and click **Save**. In **Plugins > Manage Plugins**, allow Kinetic Forge's HTTP access to `localhost`. Then connect again.
- **`Missing Joint: <name>` after Sync Keyframes:** a baked object has no matching part in the Studio model. Either the piece was renamed or left out when the pieces were brought into Studio, or the object isn't meant to be in the model, like the ground. Pieces must keep their Blender names.
- **`N parts turn too fast between frames` after Apply Keyframes:** a few fast-spinning pieces turn more than about 70° in a frame, so they can't land exactly on their keys on those frames. The warning lists how far each one misses. The animation still plays, and is only off on those pieces' fastest frames.
- **Fracture reports that Cell Fracture is missing:** Cell Fracture is a separate Blender add-on that Kinetic Forge needs to cut meshes. Install it from **Get Extensions** and make sure it's ticked under **Add-ons** (see [Installing](#blender-add-on)).
- **Kinetic Forge shows up twice in Studio:** there's more than one Kinetic Forge file in the plugins folder. Keep only the newest `KineticForge.rbxmx`.
- **Upload Animation doesn't work:** turn on **File > Beta Features > CreateAssetAsync Luau API** and restart Studio.

## Getting the pieces into Studio

There are two ways to get the fractured pieces into Studio. Both give the same result in Kinetic Forge:

- **[As an FBX file](#exporting-an-fbx-and-importing-it-in-studio):** exported from Blender and brought in with Studio's 3D Importer. Nothing extra to install.
- **[With the Roblox Blender plugin](#installing-the-roblox-blender-plugin):** uploads straight from Blender to your inventory as a package.

Whichever you use, the pieces in Studio must:

- **Keep their Blender names.** Keyframes are matched to parts by name.
- **Sit directly inside one Model**, not in nested models or folders. **Generate Skeleton** only rigs a model's direct children.
- **Be exported on the simulation's first frame.** Kinetic Forge treats each piece's first-frame position as its starting pose.

You don't need to change the pieces' origins or pivots. **Generate Skeleton** resets each part's pivot to its centre, and the keyframe export moves each piece's centre. The model's own pivot is left where it is.

### Exporting an FBX and importing it in Studio

#### Exporting from Blender

1. **Go to the first frame of the simulation.**
2. In the Outliner, click the collection that holds the pieces to make it the active collection. Its name starts with `kinetic_forge`. Then select the pieces.
3. Open **File > Export > FBX (.fbx)** and use these settings:

   | Section | Setting | Value |
   |---|---|---|
   | (top) | Path Mode | Auto |
   | | Batch Mode | Off |
   | Include | Limit to | **Selected Objects** and **Active Collection** ticked, **Visible Objects** unticked |
   | | Object Types | **Mesh** and **Other** |
   | | Custom Properties | Unticked |
   | Transform | Scale | 0.01 |
   | | Apply Scalings | All Local |
   | | Forward | -Z Forward |
   | | Up | Y Up |
   | | Apply Unit | Ticked |
   | | Use Space Transform | Ticked |
   | | Apply Transform | Ticked |
   | Geometry, Armature | (all) | Defaults |
   | Animation | (checkbox) | **Unticked.** Kinetic Forge sends the motion separately. |

4. Click **Export FBX**.

To reuse these settings, save them with the **+** next to **Operator Presets** at the top of the export window.

#### Importing in Studio

1. Open the 3D Importer (**File > Import 3D**) and pick the `.fbx`.
2. Use these settings:

   | Section | Setting | Value |
   |---|---|---|
   | File General | Import Only as a Model | Ticked |
   | | Upload to Roblox | Ticked |
   | | Import as Package | Unticked |
   | | Add to Workspace | Ticked |
   | | Insert Using Scene Position | Unticked |
   | | Keep Zero Influence Bones | Unticked |
   | | Set Pivot to Scene Origin | Ticked |
   | | Anchored | Unticked |
   | | Uses Cages | Unticked |
   | File Transform | World Forward | Front |
   | | World Up | Top |
   | File Geometry | Scale Unit | Stud |
   | | Scale Factor | 1 |

3. Click **Import**, then check that the pieces sit directly inside the imported model.

**Anchored**, **Insert Using Scene Position** and **Set Pivot to Scene Origin** don't affect the animation:

- **Generate Skeleton** anchors only its root part.
- The pieces' layout relative to each other is what matters, not where the model is placed.
- Part pivots are reset when the skeleton is generated, and the model's pivot is kept.

### Uploading with the Roblox Blender plugin

Roblox's official [Blender plugin](https://github.com/Roblox/roblox-blender-plugin) uploads meshes from Blender straight to your Roblox inventory, so you don't have to export and import files by hand.

#### Installing the Roblox Blender plugin

You only need to do this once.

1. If you've installed an older version, remove it first. Open **Edit > Preferences > Add-ons**, search for "Roblox", expand **Upload to Roblox**, click **Uninstall**, and restart Blender.
2. Download the latest `.zip` from the plugin's [Releases page](https://github.com/Roblox/roblox-blender-plugin/releases). Don't unzip it.
3. In **Edit > Preferences > Add-ons**, click the **⌄** menu at the top right, choose **Install from Disk...**, and pick the `.zip`.
4. Search for "Roblox" and make sure **Upload to Roblox** is ticked.
5. In the 3D viewport's sidebar (press **N**), open the **Roblox** tab and click **Install Dependencies**.
6. When Blender reports "Installation complete!", restart Blender.
7. Back in **Edit > Preferences > Add-ons**, expand **Upload to Roblox** and untick **Bake Animation**. Kinetic Forge sends the motion to Roblox separately, so the upload only needs the meshes. With it ticked, uploading a collection of baked pieces can stop Blender responding for a long time, because the plugin exports every piece's animation onto every other piece.

#### Signing in

1. In the **Roblox** tab, click **Log in**. Your browser opens a Roblox authorization page.
2. Log in, choose the account or groups you want to upload to, then click **CONTINUE** and **CONFIRM AND GIVE ACCESS**.
3. When the browser says you're logged in, close it and go back to Blender.
4. Pick where uploads go from the **Upload to:** dropdown.

#### Uploading fractured pieces

1. **Go to the first frame of the simulation before uploading.** Kinetic Forge treats each piece's first-frame position as its starting pose, so the pieces in Roblox must be where they are on that frame.
2. Select the collection that holds the pieces. Fracturing puts them in a collection whose name starts with `kinetic_forge`. Selecting the collection uploads all the pieces as one asset. Selecting individual pieces instead uploads each one as a separate asset.
3. Click **Upload**.
4. In Roblox Studio, open **Toolbox > Inventory > My Packages**. The list isn't sorted, so search for the collection's name, then insert it.

The upload arrives as a package. To pull in later re-uploads automatically, select its `PackageLink` in Studio and turn on **AutoUpdate**. Updates overwrite any changes you made to it in Studio. Blender remembers which asset to update in the collection's **Roblox Package ID** custom property. Delete that property to upload as a new asset instead.

## Developing

Only needed to work on Kinetic Forge itself.

### Dev dependencies

| Dependency | Used for | How to get it |
|---|---|---|
| [Visual Studio Code](https://code.visualstudio.com/) | Editor. The **Build plugin** task (**Ctrl + Shift + B**) builds the Roblox plugin into Studio | code.visualstudio.com |
| [Luau Language Server](https://marketplace.visualstudio.com/items?itemName=JohnnyMorganz.luau-lsp) extension | Luau type checking and completions. `generate_style_types.py` also reads its Roblox type definitions | VS Code Extensions view |
| [Blender Development](https://marketplace.visualstudio.com/items?itemName=JacquesLucke.blender-development) extension | Running and reloading the add-on in Blender from VS Code | VS Code Extensions view |
| [Python](https://www.python.org/) 3.10 or newer, and the Python and Pylance extensions | Python editing, building the Roblox plugin (`tools/build_plugin.py`), and running `generate_style_types.py` | python.org, and the VS Code Extensions view |
| [`bpy`](https://pypi.org/project/bpy/) and [`fake-bpy-module`](https://pypi.org/project/fake-bpy-module/) | Blender API completions in VS Code | `pip install bpy` in `.venv`, and `pip install fake-bpy-module --target typings` |

### Working on the Roblox plugin

Build the plugin straight from VS Code with the **Build plugin** task: press **Ctrl + Shift + B**, or use **Terminal > Run Build Task**. It runs `tools/build_plugin.py`, which turns `roblox/KineticForgeMain` into `KineticForge.rbxmx` in Studio's local plugins folder (`%LOCALAPPDATA%\Roblox\Plugins`). Studio reloads a local plugin when its file changes, so building is enough to try a change. To build somewhere else, pass a path: `python tools/build_plugin.py out/KineticForge.rbxmx`.

Files become instances like this:
- `init.legacy.luau` makes `KineticForgeMain` a Script with the modules inside it.
- Every other `.luau` file becomes a ModuleScript.
- A folder with an `init.luau` becomes that module, with the folder's other modules inside it.
- Type definition files (`.d.luau`) and non-Luau files are left out.

New, renamed and deleted modules are picked up on the next build, with nothing to register. Require modules with string paths (`require("./Trove")`, or `require("@self/Types")` from an `init.luau`), so the Luau Language Server can follow them without a sourcemap.

Keep only one copy of the plugin in the plugins folder. Any other Kinetic Forge plugin file there loads too, such as an old `KineticForge.rbxm`, and the build warns when it finds one.

The entry script, `init.legacy.luau`, only creates the toolbar, button and widget, and starts `App.luau`, where the plugin's own code is. Anything App creates must go in its Trove, so the plugin can be closed and started again cleanly.

### Building the release files

Each release on the Releases page needs the add-on and the plugin, built from the repo root:

```powershell
& "<path to blender.exe>" --command extension build --source-dir blender/kinetic_forge --output-dir dist
Move-Item dist/kinetic_forge-*.zip dist/kinetic_forge.zip -Force
python tools/build_plugin.py dist/KineticForge.rbxmx
```

Use Blender's builder for the zip, not `Compress-Archive`. Windows PowerShell's `Compress-Archive` writes paths with backslashes, which Blender's installer may not read, and it would also pack `__pycache__`. Blender puts the manifest at the zip's root and leaves out cache files. `Move-Item` drops the version from the name, since the guide refers to `kinetic_forge.zip`. Delete any older zip in `dist/` first, so only one matches.

Attach these five files to the release:
- `dist/kinetic_forge.zip`
- `dist/KineticForge.rbxmx`
- `UNBAKED_SCENE.blend`
- `BAKED_SCENE.blend`
- `DemoModel.rbxm`

The guide sends new users to the Releases page for all five. `DemoModel.rbxm` must hold the same pieces as the demo scenes, with the same names, so re-export it if the scenes change.
