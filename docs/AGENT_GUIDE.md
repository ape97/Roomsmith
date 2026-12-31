# Agent guide: working with Roomsmith from Claude Code

Roomsmith exposes 124 tools (full reference: `MCP_API.md`). An agent edits the same project the user has open; every agent edit is
one undo step ("Agent: ...") and the user can switch agent write access off at any time.

## 1. Connect Claude Code

1. Start Roomsmith and open a project (the app serves the tools only while it runs).
2. Open the **Agents** panel in Roomsmith. It shows the exact command and a "Copy setup command" button. It looks like:

   ```
   claude mcp add roomsmith -- /Applications/Roomsmith.app/Contents/Helpers/roomsmith-mcp
   ```

   For a development build use the path of the built helper instead, for example
   `<repo>/.build/debug/roomsmith-mcp`. Run the command once in a terminal; afterwards `claude mcp list` shows `roomsmith`.
3. Start (or restart) `claude`. The tools appear under the server name `roomsmith` (names as in `MCP_API.md`; the client may
   show them prefixed, e.g. `mcp__roomsmith__...`).
   Without an MCP client you can test from a terminal: `roomsmith-mcp tools` lists the tools and
   `roomsmith-mcp call scene.list_objects '{"kind":"furniture"}'` calls one; `roomsmith-mcp tools scene.move_objects` prints
   the description and JSON schema of one tool (over MCP: `app.list_tools` with `names`).
4. In the Agents panel the status line changes to "Agent connected". The switch "Allow agents to change the project" controls writing;
   with it off every read still works and `dryRun` calls still validate, writes fail with `WRITE_LOCKED`.

If the helper reports `NOT_RUNNING`, Roomsmith is not running. `UNAUTHORIZED` means the token file in
`~/Library/Application Support/Roomsmith/` changed; restart the helper (restart `claude`).

## 2. The safe workflow: list, get, move

Never guess ids or positions. Always:

1. **List**: `scene.list_objects` with `kind`, `query`, `roomId` or `category`. Each row has `id`, `name`, `rev`, position.
2. **Get** (when details matter): `scene.get_object` for footprint, group, state and the current `rev`.
3. **Change** with the revisions you just read:

   ```json
   {"tool":"scene.move_objects",
    "arguments":{"ids":["<id>"],"delta":{"x":-250,"y":0},
                 "expectedObjectRevisions":{"<id>":12}}}
   ```

   If the user touched the object in the meantime you get `CONFLICT`; list/get again and decide anew. Do not retry blindly.
4. **Check the result**: the response lists `changes` and the new positions. Report what changed, in plain words.

Useful habits:

* **Preview first** for anything non-trivial: add `"dryRun": true`, read `changes`, then repeat without it.
* **Several edits that belong together**: `app.batch` (one commit, one undo step, atomic; max 100 steps). Add
  `"check": ["clearances","collisions"]` to get the findings the steps add and resolve, instead of running the reports
  before and after (works with `dryRun`). Findings that only get tighter or wider are not listed; for those compare
  `report.clearances`.
* **Take back a mistake**: `history.undo` (note: it undoes the most recent edit of anyone, also the user's). Prefer reading `canUndo`
  context first via `app.get_active_project`.
* **Follow the user**: `app.subscribe_changes` shows what the user changed meanwhile.
* Lengths are integer millimetres, angles degrees, X east, Y north. "250 mm to the left" is `delta.x = -250`.
* Change only what was asked. Untouched objects must keep their `rev`.
* `project.save` only works when the user already saved the project once (otherwise `NO_FILE`); ask the user to save first.

Frequent arguments (full reference: `MCP_API.md`; unknown names are rejected):

| Tool | Arguments (`*` = required) |
|---|---|
| `scene.list_objects` | `kind` (not `kinds`), `query` (name substring), `levelId`, `roomId`, `category`, `limit`, `cursor` |
| `scene.get_object` | `id`* |
| `scene.move_objects` | `ids`*, then `delta` or `to` (`to`: one object) |
| `furniture.create_instance` | `definitionId`*, `position`* (footprint centre), `rotationDeg`, `size`, `levelId`, `name`, `id`, `options`, `allowsOverlap`, `allowsDoorOverlap` |
| `furniture.replace_definition` | `fromId`*, `toId`*, `instanceIds`, `removeOld` |
| `library.list` | `query`, `section`, `status`, `categoryId`, `limit`, `cursor` |
| `app.batch` | `steps`* (each `{tool, arguments}`), `check`, `dryRun` (on the batch, not on a step) |

**Front view of a piece:** `render.scene_image` with an `orbit` camera, `target` = the centre of the piece, `yawDeg` = its
`rotationDeg` and `pitchDeg` 0 (omitted, the current tilt stays); keep `distanceMm` small enough that the camera stays
inside the room.

## 3. Example prompts (copy and paste)

Mapping for the first prompt: "sofa A" is the instance "Modular sofa - Corner A" of the built-in modular sofa (`catalog.insert_builtin`
key `sofa.modular`); "configuration 2" is `furniture.save_configuration` on that sofa's group with the name "Configuration 2";
wall snapping is `project.update_settings` with `snapEnabled` and `snapToWalls`.

**Move, snap, save a configuration**

> Show me all sofas in the living room, move sofa A exactly 250 mm to the left, turn on wall snapping and save this arrangement as configuration 2. Change nothing else.

Expected tool sequence: `scene.list_objects` (`category` "sofa" or `query`, `roomId` of the living room) -> `scene.get_object` ->
`scene.move_objects` (delta x -250, `expectedObjectRevisions`) -> `project.update_settings` (`snapEnabled: true`, `snapToWalls: true`) ->
`furniture.save_configuration` (group of the sofa, name "Configuration 2").

**Inspect only (no writes)**

> Give me an overview of the project: levels, rooms with areas, and how many pieces of furniture are in each room. Do not change anything.

**Add a room with furniture**

> On the ground floor, create a room "Study" of 3.5 m x 4 m in the north-east corner, put a desk against the north wall and a chair in front of it. Show me a dry run first.

**Rearrange safely**

> Rotate the armchair in the living room by 90 degrees clockwise and move the lamp 300 mm closer to the window. Use revisions so you do not overwrite my edits, and tell me if something is locked.

**Collisions**

> Check the bedroom for overlapping furniture and openings that are blocked by furniture. Propose fixes, apply only the ones I confirm.

**Catalog**

> Search the catalog for a 2 m wide sofa under 1500 EUR and link it to the sofa in the living room.

**Undo**

> Undo your last change.

## 4. Prompt kit and furniture skill

* [AGENT_PROMPTS.md](AGENT_PROMPTS.md): ready-to-paste prompts (furnish a room, build from a product link or photo, lamps,
  moods, checks, export, compare layouts) and a step-by-step recipe for detailed furniture that even small models can follow.
* [skills/roomsmith-furniture/SKILL.md](skills/roomsmith-furniture/SKILL.md): the same recipe as a portable skill. Copy the
  folder `roomsmith-furniture` into your client's skills folder.

### Other MCP servers next to Roomsmith

Optional. An MCP client can be connected to several servers at once, so a server that knows products (sizes, prices,
links, pictures) works well next to Roomsmith. Roomsmith neither ships nor needs one.

1. Ask the product server for the outer size, the price and the link. Take sizes from its data, do not guess missing ones.
2. Build the piece with `furniture.create_definition` (millimetres) or change a design with `furniture.update_definition`.
3. Keep price and link with `catalog.create_product` and `catalog.link_product`, with the date the price was read.
4. Check with `render.scene_image` and `scene.check_collisions`.

Only use a source whose terms allow it, and do not publish other people's product pictures or data with your project.

## 5. Things to know

* Objects the user locked (`scene.set_locked`) give `LOCKED`; do not unlock them unless asked. The same goes for the building lock: with `settings.buildingLocked` on, every edit of a wall, room (floor), skirting board, door or window fails with `LOCKED`, furniture stays editable; switch it with `project.update_settings {buildingLocked}` only when asked.
* **Skirting boards are building elements, not furniture.** Use `geometry.add_skirting` (a whole room by `roomId`, or one board from `start` to `end`) and `geometry.update_skirting`; do not fake them with furniture boxes. Furniture standing on the floor docks at the front of a board, not at the wall behind it. Boards do not follow when a wall or room is moved (move or recreate them), the bill of materials and room reports do not count them, and oblique corners may keep small gaps.
* `BUSY` means the user or the app is in the middle of something this call would disturb (an edit in progress, the updater at work). Wait a moment and retry once.
* **Updates:** a result with `updateAvailable` means a newer Roomsmith exists. Tell the user once, show the changelog from `app.check_update`, and only if they agree save the open projects and call `app.install_update`. The app restarts; after a few seconds check `appVersion` with `app.get_capabilities`. Do not replace the app any other way.
* Long polls: `app.subscribe_changes` with `timeoutMs` at most 30000 (the client call times out at 60 s).
* Every call is recorded in `agent-audit.jsonl` and shown in the Agents panel under "Recent calls".
* The tools cannot run shell commands or touch other files; saving writes only the project's own file.
* At most 8 lamps render at the same time (the strongest switched-on ones; `light.get` counts the rest as `skipped`).
* `furniture.create_definition` builds from primitive shapes and cannot take meshes or image textures. For those, make a
  USD/USDZ file and use `catalog.import_model` (needs a saved project). Author the model like this:
  * Y up, units in metres, front facing +Z.
  * Faces turned outward: back faces are not drawn.
  * No face in the same plane as the surface it stands on (the lowest point of the model is put there), or it flickers;
    give flat things some thickness.
* **Rebuild from photos exactly.** The server sends this rule in its MCP `instructions` too. When the user gives photos of real furniture, windows, doors or fixed parts (kitchen, bath, floor, walls), copy them as they are: shape, legs, handles, frames, materials, colours and proportions, not a generic stand-in. Take sizes only from the user, the project or source plan, or a reliable product sheet. Never guess; if a size is missing, say so. Build windows and balcony or terrace doors openable, with real frames and handles: use `tiltTurn1`, `tiltTurn2`, `balconyDoor` or `balconyDoor2` (a window that can open gets a lever handle by itself), and check the result in the 3D view with `walk.toggle_door` (`mode` turn or tilt). Ignore furniture in the photos that the user says is not theirs.

## 6. Working rules for agents

* Never claim a result that was not read back from a tool response; report failures and `dryRun` results as what they are.
* Lengths are integer millimetres; do not round or "fix" values silently. Corrections must be visible and undoable.
* Every change goes through the tools (one undo step each); never edit project files on disk while Roomsmith has the project open.
* The user's data stays local: do not copy project contents, photos or tokens into other places.
