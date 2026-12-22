# Chunksee

A Mac app for viewing Minecraft: Java Edition worlds. It's built on [ChunkseeKit](https://github.com/fahlman/ChunkseeKit), the open-source engine that reads world saves.

It shows a top-down view of a world, the structures and places found in it, and where its players were last.

## Using Chunksee

Choose **Help ▸ Chunksee Help** for a short introduction to opening and exploring a world,
with a link to this guide. Help opens only when requested.

1. Choose **File ▸ Open…** and select a world's folder inside a `saves` folder in your Minecraft
   folder (usually Library ▸ Application Support ▸ minecraft in your home folder). Library is
   hidden, so in the Open panel press Shift-Command-G and enter
   `~/Library/Application Support/minecraft/saves`, then choose a world's folder. Chunksee shows
   the saved data it can read. The world does not have to match the version of Minecraft
   installed on your Mac. If a dimension was saved only in an older format that Chunksee cannot
   display, it says so in place of the map, with steps to update the world in Minecraft.
2. Each dimension opens as its own document: the Overworld, the Nether and the End. Each keeps its
   own map position, zoom, search, navigation history and measurement. They open as windows or
   tabs, following your tab preference in System Settings, and **Window ▸ Merge All Windows**
   gathers them into tabs. **Navigate ▸ Dimension** brings another dimension to the front or
   reopens one you closed, and macOS restores open dimensions when you reopen the app.
   Custom dimension labels use readable words, such as "Sky Realm" for `example:sky_realm`.
   If two dimensions would have the same label, their full IDs distinguish them, for example
   "Caves (mod_a:caves)" and "Caves (mod_b:caves)".
3. To move around the map, drag, scroll with two fingers on a trackpad, or use the arrow keys.
4. To zoom, pinch, hold **⌘** while scrolling, use a mouse scroll wheel, or press **⌘+**, **⌘−** and **⌘0**.
   Zoom In and Zoom Out work with or without **Shift**, like Preview. The current zoom percentage
   appears in the toolbar; click it for a slider, −/+ buttons, editable percentage and presets.
   **Actual Size** returns to 100%; **Fit World** fits all saved terrain in the current dimension into
   the window. You can zoom in to 3,200%.
   To look underground, click **Surface** in the toolbar and choose **Cutaway**. Use the slider,
   enter a whole **Y** coordinate, or use the stepper for one-block changes. The map updates when
   you release the slider and shows terrain at or below that height, including cave floors.
   Choose **Surface** to return to the normal map. **View ▸ Map Height…** (**⇧⌘Y**) opens these
   controls from the keyboard; **View ▸ Surface** (**⌥⌘Y**) switches between Surface and Cutaway.
   **View ▸ Increase Y Level** (**⌃⌘+**) and **Decrease Y Level** (**⌃⌘−**) move one block at a time;
   hold the keys to keep stepping. From Surface, either command steps the remembered Y and enters
   Cutaway. Like Zoom, both commands accept the shifted and unshifted keys. Plain arrow keys still
   move around the map.
   In Cutaway mode, type the height and press Return. Selecting an item with a known Y also sets
   the cutaway height. Surface stays on Surface and remembers that Y for later. Each dimension
   remembers its own height and mode.
   The slider follows that dimension’s known build limits; the number field accepts any Y coordinate.
   If Chunksee cannot read the dimension’s height range, use the number field and stepper.
5. Structures found in explored areas (villages, strongholds with their End portal rooms, ancient
   cities, fortresses and more) appear on the map; choose which kinds in **Structures** in the
   sidebar. Mineshafts and Nether fossils start hidden because there are so many.
6. Places from the world's point-of-interest data appear too: Nether portals and village bells by
   default, and beds, villager workstations, bee nests and more from **Places** in the sidebar. Beds and
   workstations a villager has claimed are dimmed. **Monster Spawners** lists every spawner by the mob it
   spawns ("Zombie Spawner", "Empty Spawner"): one may be in a monster room, a mineshaft or a fortress, or
   placed by a player, so where it is tells you which.
   **Unopened Loot** shows sealed containers, including chest minecarts and buried treasure, and
   starts hidden. Names describe the saved loot table (for example, “Monster Room Loot”), without
   predicting the items inside or where the container was placed. Opened containers leave this
   group when the world is refreshed. Search `place:loot` to find them.
   A villager's inspector shows its **Profession** and trading rank when applicable. Ordinary
   unemployed villagers and nitwits have no rank; an untraded farmer still shows Novice.
7. Click a Nether portal to see in the inspector where it leads: the matching portal in the other dimension (with a
   button to jump there), a warning if the link is one-way, or a warning that going through would
   make the game build a new portal. Portals that don't link both ways carry a small badge.
   To plan a new portal, right-click its proposed location and choose **Plan Portal Here…**, or
   choose **Navigate ▸ Plan Portal Here…** for the map's center. Edit **X Y Z** to see the matching
   coordinates in the other dimension and the saved portal it would link to. You can copy either
   location or show it in that dimension's window. The prediction uses the proposed entrance block
   and saved portal data; it does not build anything or predict a return trip. Planning is available
   in the Overworld and Nether.
8. Find items with the search field in the toolbar (**⌘F**): type an item ("diamond", "golden apple")
   or a custom name to list every chest, barrel, shulker box, minecart and player inventory holding it,
   most items first. Each dimension lists the results in it; choose one to jump there. They show as yellow pins.
   Item names keep their kind beside a custom name, such as `Diamond Sword “Excalibur”`, in
   search, equipment and trades. Trade searches also match custom names on either cost or the
   item for sale. Written books retain their title and author.
   Start with `structure:`, `place:`, `creature:`, `pet:`, `villager:`, `trade:`, `biome:` or `block:` (ores, ancient debris, spawners…) to search one kind
   ("biome:pale garden"). Choose **Save Search** at the start of Search Results to keep it in Saved Searches,
   where its eye button keeps its pins on the map.
   Block searches list the nearest 200 matching chunks in this dimension. They start from the
   selected player's saved position, or the map center when no player is selected, and search
   farther away in the background. A player origin follows that player's updated saved position;
   panning, zooming and choosing a result keep the search origin. Each window keeps its own origin,
   including for saved searches. Ore groups and their names come from the selected game files and
   the world's data packs.
   Results show the place's name; select one to see its matching contents, count and location in
   the inspector. The section heading shows how many results are listed when there are more than 200.
9. Players appear on the map at their last saved position, with their last death (✕) and respawn
   point (bed). Each dimension's sidebar lists the players last seen there; choose one to jump to them and see their
   inventory, health, gear and pets in the inspector, or click their marker for the same details.
   Use the eye button beside a player in the sidebar to show or hide that player's markers.
   **Find Player Names…** at the start of Players opens **Settings**. Choose your Minecraft folder there so Chunksee
   can read the names Minecraft remembers, item pictures and map colors. Chunksee uses the newest
   installed Minecraft release in that folder; if no release is installed, it uses the newest installed version.
   A notice tells you when the world was saved with a newer version than those game files, while
   Chunksee continues to show what it can read. **View ▸ Use Game Artwork** turns item pictures
   and map colors from the game on or off; names from the game remain available.
   Inventory slots, equipment, trades, Storage and matching items in search details share those
   pictures, including three-sided blocks, closed chests, shulker boxes, shields, banners,
   decorated pots, conduits, copper golem statues, mob heads, and colored or straw beds,
   saved leather and potion colors, and saved
   item-model overrides when the selected model is available. Armor pictures also show saved
   trim materials, while preserving any leather dye. Saved custom-model choices
   and colors are respected when the chosen game archive supplies their definitions.
   Shields also show their saved base color and patterns, and banners show their cloth color
   and saved patterns when the chosen game files supply the resources. Decorated
   pots show the patterns saved on each side. Mob heads use their still pose. Player heads show
   the default skin or a skin supplied by local game resources; skins requiring an online lookup
   and animated models retain their category symbols. Items also keep those symbols when a picture's
   resources are unavailable.
   The Normal map also averages the visible top textures of supported block models. Water uses
   each block column's available biome water color with artwork on or off. With artwork on,
   grass, leaves and vines also use biome colors, including enabled data-pack overrides.
   Cutaway uses the biome at the displayed height. Where biome colors are unavailable,
   the map keeps its standard colors. With a saved seed, biome boundaries follow Minecraft's irregular
   borders, including neighboring chunks. Missing seed or neighboring biome data keeps the
   standard colors; saved per-block biomes use their direct values. Border colors are not blended by default.
   At **800% zoom** and above, supported land blocks show their top textures, with saved
   orientation, position-based variation, biome tints and the same terrain lighting. Water,
   highlighted blocks and unsupported models keep the usual map colors; Height keeps its scale.
   Close-up textures load only when you zoom in. They reuse the cached surface; missing cache
   data is rebuilt when needed.
   No Minecraft artwork is included in Chunksee. You can also turn on looking up other players' names
   from Mojang there; it's off until you do. Faded markers belong to players who haven't joined since the world was upgraded.

Sidebar rows show names and icons only. Select any item in the sidebar or on the map to open its
details in the inspector: structures, places, biome areas, saved places and search results all have
panels, alongside pets, players and in-game maps. Coordinates use the same location control: click
to jump, or Control-click for Copy Coordinates, Save Place, Measure Distance and Plan Portal Here. Unknown heights
remain absent, and items in an unavailable dimension still show details without moving the map.

Enchantment labels retain the saved level, including `Sharpness I`. Level `I` is omitted only
when the available game or data-pack definition says the enchantment has a single level.
If the definition is missing, the saved level stays visible.

Chunksee only reads your world; it never changes it. Each dimension is a native Mac document in
its own window or tab. **File ▸ Open Recent** and window restoration follow your macOS settings, including
your preference for reopening windows after quitting. You can select several world folders in
the Open panel; opening a dimension again brings its existing window or tab forward. Clearing Open Recent
leaves your open worlds available.

Chunksee stays out of Finder’s **Open With** list because macOS identifies these world folders
as ordinary folders. **File** offers opening and closing commands; viewing a world has no save,
rename or move commands. When updating from the previous window system, reopen your worlds once
with **File ▸ Open…**; macOS will remember them from then on.

**View** includes zoom, World Info, Storage, Time Spent, World Border, sidebar and inspector commands.
**View ▸ Map Style** offers Normal, Height and Water Depth. Each dimension remembers its choice.
Normal shows the floor through shallow water, fading to the water's own colour as it gets deeper.
Height uses that dimension’s saved build limits and sea level; it is unavailable when the limits
can’t be read. Water Depth colors water from shallow to **32 or deeper**, leaving land recognizable.
Both styles also work in Cutaway. Their legend explains the colors, and switching to Normal reuses
its cached tiles.
**View ▸ Map Style ▸ Blend Biome Colors** smooths grass, foliage and water colors across biome
boundaries using Minecraft's default five-by-five neighborhood. It starts off and is remembered
separately by each dimension tab. Where neighboring data is missing, the center's original color
is kept. Height colors are unaffected.
**Dark Spots** in View and the sidebar marks low light in red and unknown light with stripes.
It checks the space one block above the displayed surface at night, including in Cutaway; a torch
can therefore remove the red highlight. This is only a light check, not a guarantee that monsters
can spawn: terrain, room, difficulty and other spawning conditions are not checked. Missing or stale
saved lighting stays unknown. The layer starts off and remembers each dimension's choice. Hover
over the map for the light result, or read its legend; exported images include the same treatment.
**World Border** in View and the sidebar shows or hides a saved border smaller than Minecraft's
default limit. It starts shown, remembers each dimension's choice, and applies to exported images
too. The controls are disabled when the dimension has no limited border.
**Fit World** uses **⌘9**; **Actual Size** uses **⌘0**. **Edit ▸ Find** contains **Find…** (**⌘F**)
and **Save Search** (**⇧⌘F**). **Navigate** jumps to coordinates, the world spawn or another dimension. Choose
**Navigate ▸ Go to Coordinates…** (**⇧⌘G**) and enter X and Z to center the current dimension's
map there without changing zoom, or **Navigate ▸ Go to Spawn** (**⇧⌘H**) to return to the world spawn. In player details,
**Locations** offers the saved last position, last death and respawn point when available. VoiceOver can also explore
the individual visible map locations and center the map on them. Every location jump keeps that
dimension's current zoom, including player locations, portal links and in-game maps. Use the zoom
control or **Fit World** when you want to change the scale.

**View ▸ Lighting** offers Saved Time and Daylight, remembered for each dimension. Saved Time
uses the world’s last saved sun direction and night color, with a moon-phase label. It updates
when Minecraft saves, without scanning terrain again. Choose Daylight for constant lighting.
Increase Contrast keeps nights brighter. Height maps keep their original palette.
Saved lighting needs readable dimension definitions and timelines from the world and selected
game files; unsupported or no-skylight dimensions keep Daylight. This does not simulate time between saves.

**View ▸ Lighting ▸ Cast Shadows** lets trees, cliffs and other terrain cast shadows onto
land and water. It starts on and remembers each dimension’s choice. Shadows follow Saved Time’s
sun or moon; Daylight uses a fixed northwest light. Increase Contrast makes them lighter.
Shadows use the displayed surface, including a cutaway, and appear in copied and shared images.
They consider nearby terrain up to one region along the light ray; unseen overhangs and caves
are outside this top-down view.

**Back** and **Forward** in the toolbar or **Navigate** menu (**⌘[** and **⌘]**) restore the
previous location and zoom within the current dimension. A jump to another dimension happens in
that dimension's own window. Panning and zooming adjust the current view; a new jump after going back
starts a new path.

Choose **Navigate ▸ Save Place…** (**⌘D**) to name the location at the map's center, or right-click
a map point and choose **Save Place…**. Your **Saved Places** appear in their dimension's sidebar and on the
map; click a sidebar place to visit it. Its map and sidebar context menus both offer Rename,
Copy Coordinates, Measure Distance from Here, Plan Portal Here and Remove. Places are
kept per world in Chunksee's preferences and remain available when the world is reopened or moved.
The **Saved Places** group under **Places** shows its count and an eye that hides or shows its pins
without removing the list. Each dimension remembers that choice. Creating or visiting a saved place
reveals its dimension's pins; renaming keeps visibility unchanged.

Right-click or Control-click a marker or block and choose **Copy Coordinates** to copy X, Y and Z
as three numbers separated by single spaces, ready to paste into a Minecraft command (for example,
`-9 64 1`). Markers use their saved height; terrain and saved places use the displayed block's height.
With the map selected, **Edit ▸ Copy** (**⌘C**) copies an image of the map as shown; the toolbar's
Share menu sends the current view. Choose **Create Map Image…** from that menu or **View**
to make a PNG of the visible area, the whole dimension, or the rectangle between two measurement
points. Choose a scale, whether to include markers and the grid, then **Create Image**. The sheet
shows its pixel dimensions and estimated file size before starting, and offers **Copy Image**
and **Share Image** when it finishes. **Fit Image** chooses the most detailed scale within the
size limit; rendering uses the current map style and Surface or cutaway height and can be canceled.
The map and exported images share a legend for shown overlays:
the active map style’s scale, Dark Spots light key, Time Spent color scale, Slime Chunks color key and World Border line key.
To measure a distance, turn on the toolbar's ruler or **View ▸ Measure Distance** (**⇧⌘M**), then
click two map points. The line and distance remain attached to those blocks as you pan and zoom.
A third click starts a new measurement; **Clear** or **Escape** clears it, and another **Escape**
exits the tool. Each dimension keeps its own measurement.

With **Grid** enabled, individual block lines appear at **800% zoom** and above.
Chunk and region boundaries remain emphasized, with their coordinates along the map edges.

Land shading shows gentle slopes and steep cliffs with different contrast, including ridges in
both directions. Where the save supplies a sea level, land is brightest near it and slightly darker
far above or below it. Water keeps its depth shading, and the Height view keeps its colour scale.

Map colours, selected block materials and surface heights are kept in Chunksee's cache folder, so reopening a world can
reuse them; any part of the world that has changed since is drawn again. Lighting is applied after
loading the cached surface.

### Show or hide blocks

Use **View ▸ Show/Hide Blocks…** to hide a block and see below it, or highlight a block while
dimming the rest of the map. Search the block names saved in the current dimension, make your
choices, then choose **Apply**. **Hide Leaves** selects saved blocks in Minecraft's leaves group;
each block can also be changed individually. If that group is unavailable, use the individual
choices. Some saved palette names may not currently occur on the map.

Turn off **Apply Block Choices** to see the ordinary map without forgetting your choices. Each
dimension remembers its own settings. Hover details, copied block coordinates and map images
follow the filtered surface; no world data is changed.

## Building

Building requires Xcode 27.3, and the app runs on macOS 27.3 or later. Open `Chunksee.xcodeproj`
and run the **Chunksee** scheme, or:

```sh
xcodebuild -project Chunksee.xcodeproj -scheme Chunksee -destination 'platform=macOS' -configuration Release build
```
