# Synthetic meal captures

This is an experimental data generator. It runs separately from the iPhone app, the Worker and the production benchmarks. The app never downloads the renderer or its assets. Generated files are local. Keep them outside Git.

## Reproduce a batch

Use Python 3.11 in a clean virtual environment. From this directory, run the following with an output location that has free disk space.

```sh
python3.11 -m venv /path/to/venv
source /path/to/venv/bin/activate
python -m pip install -r requirements.txt
python suite.py --out /path/to/dev-set --start 48 --count 6 --paired --views 2 --limit-gib 4
```

This generates six development scenes. Families cycle independently inside each split. See `catalog.py` for the compatible combinations. Each scene has two camera views. The salmon scene also has two layouts. Change the start index for another batch. Add `--gpu METAL` on a compatible Mac. The CPU is the default. Hardware and renderer versions can change the exact pixels and the physics simulation. The reproducibility checks compare the recipe, transforms and camera parameters independently.

Use `--width 1440 --samples 96` for 1440 × 1920 imagery. The quick preview defaults to 768 × 1024. Width must be divisible by three. Full multilayer data takes much more room than JPEGs. The suite checks a conservative estimate before each scene and leaves 2 GiB free. Both are preflight checks. Monitor actual use for large runs. Restart with the same arguments to skip complete scenes. A partial folder is kept for inspection on failure. Move it before retrying that index. Use a new destination after changing the source or configuration.

Select `--recipe pancakes` with `--menu classic`, `berries`, `banana`, `strawberry` or `shortcake`. The last option uses sliced berries, whipped cream and powdered sugar. Each fruit section has a closed mesh. A sliced strawberry has a central pith, a wet blade face, outer dimples and embedded seeds. The same material and cuts can land on a soft base with `--recipe berries` and `--menu bramble`, `strawberry`, `banana` or `mixed`. Pancake toppings can tilt as they settle. The yogurt solver estimates displacement instead. The sugar coating integrates a layer of fine clumps over the supporting surface. Below the mesh scale, packing and aeration are density assumptions. Run `python check_food.py --families pancakes berries` to check each presentation.

For cooking and serving examples, use `--recipe pasta` with `--cut penne`, `rigatoni` or `elbows`. Choose marinara, pesto, cheese, cream or `--menu ragu`. The generator makes two to four servings. Each hollow noodle has a separate sauce layer that follows the ribbing, knife cuts and inner wall. Each piece and its coating settle together using their combined center of mass. The initial turn cost estimates friction from the RMS horizontal travel of vertices about that center, with a coefficient of 0.33. A poorly supported piece can roll further about its long axis. The solver records the starting orientation, estimated pre-contact travel and final support. It approximates quasi-static contact without simulating impacts. Extra liquid flows across the vessel before deposition. The ragù includes ground beef in two forms. Fine suspended meat belongs to the sauce mixture. Larger crumbles have individual solid IDs. Cooked onion, crushed tomato, grated cheese, torn herbs and chili can be present as separate ingredients. A skillet on the kitchen counter uses a glass cooktop. Set `--setting table` for a pan on a cork trivet. With the same seed, menu and cut, a plate or bowl receives exactly one of the servings. The optional `--served` argument removes whole servings from the pan in order. This is a set of static states. The liquid and remaining solids settle again in each state.

```sh
python render.py --recipe pasta --menu marinara --seed 512 --cut penne --vessel skillet --out /path/to/pan
python render.py --recipe pasta --menu marinara --seed 512 --cut penne --vessel bowl --serving 1 --out /path/to/bowl
python render.py --recipe pasta --menu marinara --seed 512 --cut penne --vessel skillet --served 1 --out /path/to/rest
python check_transfer.py /path/to/pan /path/to/bowl /path/to/rest
```

Inspect a two-serving batch by rendering the second plate or bowl with `--serving 2` and the same seed, cut and menu. The optional remaining pan is a later view of the same food. It is compared with the full pan in a separate accounting pass.

```sh
python transfer_review.py /path/to/pan /path/to/bowl /path/to/second --remaining /path/to/rest --out /path/to/trace.html
```

Tap any target ingredient or choose a piece from the menu. A noodle includes its own coating. **Visible** selects the sharp central-ray hits. **Underneath** traces the full projected solid. With all food selected, the latter colors each pixel by the serving of the largest contributing individual part. The free sauce can flow between views. Its portion ID follows the simulated dose rather than a specific molecule.

The transfer checker verifies each sealed capture, reassembles portions from the batch inventory and compares local mesh digests for each solid. Liquid shapes are allowed to change. Volume, mass and nutrient checks include the liquid, with tolerance for single-precision mesh storage. Each state also has an independent projection of the parts, portions and nutrient maps. The contact audit treats a bonded coating and its core as one load, while retaining distinct overlap and volume statistics.

Use `--recipe salad --menu chicken-caesar` for grilled strips, croutons, Parmesan and tossed romaine. Other menus are `caesar`, `garden`, `greek` and `chicken`. Serve them on a plate or in a bowl. Each cut has its own mesh, load and material. Greens bend against the pile and a finite-volume solver distributes dressing on their triangulated surfaces. Wet areas get closed meshes. Each wetted leaf then rebalances with the mass of its dressing. This models a retained coating with no runoff between leaves. The liquid appearance includes an attenuated transparent component. Sharp masks and physical surface passes record the first interface, including dressing.

Run `python portions.py /path/to/capture --leave dressing crouton` for a Caesar salad with those components removed. The command uses solid IDs even for deposits hidden under other leaves. It does not charge for any food outside the main serving.

For an open sandwich, select `--recipe toast` and choose `--menu egg`, `--menu avocado` or `--menu avocado-egg`. The baker grows a population of gas cavities inside a dome and cuts the loaf before texturing the exposed crumb. The remaining solid uses an effective density for the finer pores below mesh resolution. The yolk uses the same triangulation as the top of the egg white up to the clipped contact line. Their volumes and distinct ingredient IDs are reported under `solver.egg`. A soft yolk uses the composition of fresh yolk (USDA 172184). The albumen includes egg white (172183), retained olive oil (171413) and optional table salt (173468) by mass. These are recipe assumptions. No evaporation is applied to the egg. A whole avocado half is pitted before the fan is cut. In the spread version the egg can hide the avocado almost entirely. Pepper, chili and sesame toppings are separate ingredients.

`--recipe toast --menu brunch` adds separately selectable mixed greens. Curved sheets represent the leaf blades and thicker vascular ribs. The model conserves each patch's mass as a pre-curved leaf drapes over its neighbors. An obstacle solve opposes deformation with slope and bending penalties and applies a relative load based on the patch's area and thickness. A final adjustment minimizes the center of mass height subject to the unilateral contact constraints. The adjustment shears the bent sheet vertically, preserving volume. This is a quasi-static approximation with bounded tilt, fixed planar coordinates and a discretized support surface. It cannot simulate sliding or unloading earlier leaves. The relative stiffness parameters and curling profiles are procedural. Use `python check_food.py --families toast --menus brunch --vessels plate board --repeat 3` for a targeted matrix.

Use `--recipe burger` with `--menu classic`, `cheese`, `double` or `garden`. The garden option is a beef burger with lettuce and tomato. The two parts of the roll, ground meat, cheese, pickles, sesame seeds, sauce, vegetables and optional side of fries have separate geometry. A double has two beef and two cheddar parts. Ingredient records aggregate their corresponding parts. Ground meat follows the lower layers through a volume-preserving shear, evaluated in the same triangles as the implicit mesher. The melted cheese bends further than the bun. Fries are cut individually, then settle against the plate and previous fries. Intrinsic volumes use estimated cooked bulk densities. Use `python check_food.py --families burger --seed 95` to check all eight meal and vessel combinations, including a double on a board with a narrow fold in the original geometry.

Use `--recipe caprese` with `--menu stacked`, `fan` or `cherry`. Tomato slices model locules, flesh and raised seeds within one solid. A limit on slope and a smoothing distance approximate bending. The final placement solves downward contact on the actual triangular underside. Whole cherry tomatoes settle under gravity before basil is laid on top. The oil and optional dark oil-and-vinegar dressing have separate volume and nutrient records. At cut edges, the dressing solver redistributes fluid onto neighboring surfaces and relaxes the pooled liquid. This approximates drainage and does not resolve each falling droplet. Use `python check_food.py --families caprese --seed 119` to exercise the full vessel and presentation matrix.

The `grill` family independently selects a main (salmon, chicken or steak), starch (mash, sweet or wedges) and vegetable (asparagus, carrots or broccoli). Supply any combination in that order or leave a slot as `any`. The menu and cuts are in `scene.json` under `solver`. The same ID covers the whole plated roast even when sliced. The surface before cutting determines the crust and internal color. Gaps between slices do not contribute mass. The USDA nutrients describe the finished food. Local fat streaks and color are surface properties, with no local nutrient assay implied.

```sh
python render.py --recipe grill --menu chicken,wedges,any --seed 1005 --out /path/to/dinner
python check_food.py --families grill --seed 2001
python archive_roundtrip.py --recipe grill --menu steak,wedges,asparagus --seed 1005
```

Wedges, carrots and asparagus are first placed over candidate contact patches. A local solver then tests tilts and limited downhill slip to minimize the height of the volume centroid. It uses the cooked geometry, a static support lattice and a friction proxy of 0.33. Earlier food stays fixed. It cannot resolve all dynamic contacts, sliding or deformation. Each settled part records the simulated drop in millimeters.

The geometry audit constructs every selected vessel, layout and fixed menu once per repeat. It uses temporary data and reports measurements as JSON lines. Pass `--repeat 2` for two consecutive seed ranges. Geometry and camera rendering are separate checks.

For an individual comparison, use two empty destination paths. The two commands below keep the ingredients and camera fixed.

```sh
python render.py --recipe salmon --vessel bowl --layout grouped --seed 21 --out /path/to/grouped
python render.py --recipe salmon --vessel bowl --layout mixed --seed 21 --out /path/to/mixed
python check_pairs.py /path/to/grouped /path/to/mixed
python compare.py /path/to/grouped /path/to/mixed /path/to/paired.html
```

For a local human review, collect one validated frame per subdirectory of a gallery. Supply an equal number of real photos in comparable situations. Use references you have permission to use. Avoid using lockbox data. Both HTML files are self-contained and include the supplied photos.

```sh
python review.py /path/to/gallery /path/to/review /path/to/real/*.jpg
```

Open blind.html before inspect.html. The first shuffles photos and renders at the same display size and collects a forced choice for each. It calculates scores in memory. It never sends results anywhere. The second switches among the available render passes. For a formal test use previously unseen images, match meal type and framing, hide image provenance, randomize order, recruit independent viewers and record viewing distance. A small pilot cannot establish visual equivalence.

## Data contract

- `scene.json` contains the seed, recipe, layout, view, lighting, shutter trajectory, pinhole intrinsics in pixels, the camera-to-world transform in metres, parts, stable local object IDs, ingredients and totals. The camera axes are right, down and forward. Pixel centers are at half-integer coordinates. Volume uses a signed tetrahedral sum over each food mesh. Grams equal volume in cubic centimetres times the configured density. Nutrients are computed from the matching USDA FoodData Central record in the repository's SR Legacy table. Values are exact for the selected recipe model. Density, cooking loss and real nutrient content remain assumptions. Every rice grain has its own mesh reference, pose and volume.
- `photo.jpg` is the processed handheld view. `rgb.exr` contains the linear path-traced exposure with finite aperture and shutter motion. `sensor.npz` stores the first simulated 12-bit RGGB exposure. The sensor model includes field falloff, photon shot noise, read noise, saturation, quantization, a registered burst approximation, local tone mapping, chroma smoothing, sharpening and JPEG encoding. The burst assumes perfect alignment. Sensor constants are experimental.
- `truth.exr` and `ground_truth.npz` describe the sharp mid-exposure geometry. Axial depth is in millimetres with zero for no hit. Normals are in world coordinates. Base color is linear. Roughness, metalness and coat are shader parameters. The ingredient mask gives the frontmost visible surface. The calorie map gives kcal per gram of the visible ingredient, independent of projected area. Summing that map does not give the calories in a meal. Background props have object IDs and contribute no meal nutrients.
- `native.exr` is a separate pinhole render at 192 × 256. `depth.npz` contains its clean first returns, a degraded estimate in mm, validity, simulated confidence and adjusted intrinsics for a portrait 192 × 256 grid. Invalid sensor samples are NaN. This is a proxy for phone output. Absolute performance on real iPhone LiDAR remains unverified.
- `VALIDATED` means the structural, projection and arithmetic checks passed. It does not certify photorealism. Loose plate and board components use convex collision proxies and a temporary Bullet simulation. The yogurt and fish recipes use vertical deposition on a submillimetre support lattice. The manifest specifies approximate contact compression for the fish recipe. Some surfaces can still overlap. None of these samples should be treated as a real weighed meal.
- Suite windows of 60 scene IDs assign the first 48 to train, the following six to dev and the last six to a held-out test set. Every view and rearrangement of a scene stays together. This experimental dataset is deliberately separate from the frozen real-world registry. Promoting it would require a new coordinated registry version and evaluation on independent real captures.

## Modeling references

The camera model takes inspiration from [Brooks et al. on sensor noise and processing](https://openaccess.thecvf.com/content_CVPR_2019/papers/Brooks_Unprocessing_Images_for_Learned_Raw_Denoising_CVPR_2019_paper.pdf). [Huang et al. describe synchronized RGB, depth and confidence](https://openaccess.thecvf.com/content/CVPR2025W/MAI/supplemental/Huang_Robust_6DoF_Pose_CVPRW_2025_supplemental.pdf). The references inform the model structure. Neither provides calibration for the generated scenes.

### Auditing volumes

New renders include `solids.npz`. Look up a part's `mesh` in `names`, then slice `vertices_m` by adjacent `vertex_offsets` and `triangles` by adjacent `triangle_offsets`. Triangle indices are local to each slice. Use `part_id` to look up the corresponding `local_to_world_m` homogeneous transform. Shared meshes have one copy and multiple poses. These solids cover food only. The background is identified in the pixel passes. The exporter checks each mesh for intersections between triangles with disjoint vertices. The validator checks for open edges, inconsistent winding and non-rigid transforms and independently integrates oriented triangle area times centroid to recover volume. This checks the integrity of each simulated solid. It cannot detect every intersection between separate foods or verify the density assumptions.

### Native-depth response study

Use the sensor ZIPs from [Diffraction, Egocentric Kitchen Capture Sample](https://huggingface.co/datasets/diffracting/egocentric-kitchen-sample) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)). We subsampled the supplied iPhone depth and confidence PNGs, summarized poses and compared distributions with simulation. No recorded frame is copied into a synthetic bundle. Keep archives outside the repository.

```sh
python study_depth.py /path/to/gallery /path/to/sensors/*.zip
```

Use `--reprocess` with an older gallery to isolate the response change using its existing clean grid. The new renderer directly traces a separate native grid even if the RGB and depth resolutions are not integer multiples. The model approximates material response, incidence, signal loss, spatially varying footprint, mixed returns and correlated registration and range errors. Albedo and specularity stand in for unknown infrared reflectance. It retains float depth. The comparison rounds both sides to mm to match the PNG encoding and masks invalid neighborhoods. The high-pass statistic measures local roughness of the output depth, **not error against physical truth**.

For a development check we used the two pepper recordings to select response parameters, reserving onion preparation as a separate recording. With stride 70, mean frame median high-pass residual over six pilot renders fell from 0.595 to 0.273 mm. The 65 sampled onion frames measured 0.285 mm. Confidence boundaries occupied 19.9% then 9.1% of simulated pixels vs 6.4% in the onion sequence. The mean frame p95 residual fell from 2.73 to 2.09 mm, further from the onion recording's 4.42 mm. Different surfaces, edge density, motion and framing also affect these numbers. This small check covers one recording setup and does not validate absolute depth accuracy, inference quality or all iPhone models.

### Camera timing

Four optical profiles sample focal length, active sensor area, crop and aperture together. A requested framing fraction and the dish diameter set distance, with handheld aim, roll, a 27° to 73° elevation and focal error. The vertical sensor dimension is the long side in portrait. The center pose at time zero is the reference for the pinhole labels. The exposure follows a translating, partially stabilized camera with three linear animation keys. The first and last row centers are separated by the readout duration. Cycles samples the [rolling shutter](https://raw.githubusercontent.com/blender/blender/v4.5.0/intern/cycles/kernel/camera/camera.h) over an interval of `exposure_s + readout_s` with a per-row duration fraction of `exposure_s / (exposure_s + readout_s)`. Phone profiles and the illumination-dependent timing range describe a simulation. They do not reproduce a specific iPhone camera or its proprietary ISP.

### Phone shadows and flash

Both generation commands accept `--device-light auto|off|torch|flash`. A case, camera rings, lens covers, diffuser and two disk emitters move with the optical axis. The case can shade food and appear in reflections. It is outside the primary view, so it is omitted from the stationary visibility mesh. The LED positions in `camera.rig` are in local Blender camera millimetres with Y up and the lens pointing down negative Z. Colors are linear RGB. All optical powers and dimensions are simulation assumptions.

Auto mode samples the light more frequently in dim rooms and keeps continuous video free of automatic strobes. Torch light is part of `rgb.exr` throughout the rolling exposure. A flash capture records ambient light in `rgb.exr` and a second centered moving-camera integral in `flash.exr`. Only the LEDs emit during the second pass. Their bounces and reflections remain. The exposure and readout allow the whole pulse to reach every row. The input to a **single** simulated Bayer exposure is `rgb + flash × camera.rig.duty`, with duty equal to the pulse length divided by the row integration time. Use `sensor.radiance` to load either case. The pulse can freeze detail while the room leaves a softer trail. This model assumes a rectangular pulse. Explicit flash in a sequence is a repeated timing stress test, without power or thermal modeling.

### Continuous handheld sequences

Separate views are independent by default. Add `--sequence-fps` to sample a single trajectory. A capture at `--view 4 --sequence-fps 12` replays the center instant at 4/12 s without needing the previous frames. The meal, camera module, stabilization strength, read noise level and residual lens and color parameters are fixed for the clip. Hand drift, orientation, focus and thin-lens extension vary over time. Frame-specific shot noise and local exposure processing are independent. Depth residual fields interpolate between random knots at different temporal scales. RGB and simulated depth share a central reference time and pose. This is a synchronized simulation and does not infer a real device's sensor latency.

```sh
python render.py --recipe toast --menu avocado-egg --seed 30 --sequence-fps 12 --views 6 --width 384 --samples 8 --photosites --out /path/to/clip
python archive_roundtrip.py --recipe toast --menu avocado-egg --seed 30 --sequence-fps 12
```

For offline visual inspection, pass the folder containing the individual frame directories to `motion_review.py`. The player keeps the photo, chosen layer and the per-ingredient weight table in sync. Use the arrow keys to step through views. Add `--mp4` to encode just the camera footage with local FFmpeg. Independent camera sets can use the player without MP4. For a controlled pair, the player checks the validation seals, ingredients, solid geometry, camera and frame indices. It shows the same layer on both layouts and estimates the grams hidden behind other ingredients in each.

```sh
python motion_review.py /path/to/clip /path/to/replay.html --mp4
python motion_review.py /path/to/grouped /path/to/pair.html --compare /path/to/mixed
```

### Pixel correspondences

Use `--flow` with at least two views to get geometric optical flow. This works for independent views as well as clips. Neighboring frames have `prev` and `next` records as applicable. Coordinates refer to the sharp pinhole image at the center of the exposure. Blur, refraction, rolling readout, highlights and the motion of a specular reflection have no unique point correspondence in the JPEG.

* `environment.npz` stores the evaluated triangle meshes outside the food catalog, in world meters. Combined with `solids.npz`, this reproduces the segment queries in `visibility.py`.
* `flow.npz` holds `source_consistent` and the per-direction arrays, such as `next_delta_px` and `next_status`. Add the horizontal and vertical displacement to the source center (column + 0.5, row + 0.5). Only status 3 is a visible correspondence. Status 0 has no source, 1 leaves the destination frustum, 2 is blocked and 4 is uncertain. Outside and missing entries have zero displacement by convention.
* `point_z_mm` is the depth that the original point would have in the new view. `first_z_mm` and `first_object_id` describe the first surface on the exact subpixel ray to that point. They include transparent geometry. A nearer surface more than 0.025 mm away blocks the point. An independent registration pass checks same-camera rays against the renderer and marks conflicting source samples. The tolerances are for floating point and mesh precision.

### Controlled rearrangements

In the salmon pair, individual grains land on the inside of the bowl or plate. The long-grain size prior uses reported [freshly cooked Langi grain lengths and aspect ratios](https://www.sciencedirect.com/science/article/pii/S0260877418302991). The medium-grain sizes and density are estimates. A portion of the rice, edamame and garnishes can land on top of the fish. Salmon and edamame test both their landing sites and their final orientations against the existing geometry. They can slide, tilt and settle. A poorly balanced piece can try up to nine more sites. Supported sites take priority, followed by gravitational potential and contact area. The contact record gives vertical displacement, slip distance, sampled area, centroid margin and trial count. The paired validator compares local vertices, triangles, ingredient assignments, masses and calibration. Across camera views it also requires identical transforms. This can isolate presentation effects in a deliberately controlled experiment. It cannot explain what happened in an unrelated real scan without measurements of that scan.

### Mass and protein by pixel

Rendering a bundle also requires a C++17 compiler on macOS or Linux. The first projection builds the adjacent `volume_pixels.cpp` in a temporary directory. Set `CXX` to the compiler executable to override `c++`. Run `python -m unittest` for the geometric controls and sensor checks.

`mass.npz` contains `grams[ingredient_id - 1, y, x]`. This integrates all simulated material inside each sharp camera pixel's pyramid, including completely covered solids. The generation model treats individual ingredient masses as additive even where soft contact allows a small overlap. For each oriented triangle, clipping in homogeneous camera coordinates gives its in-frame part. Clipping in screen coordinates with affine reciprocal depth then gives its intersection with each pixel. A fan triangle with signed projected area A and axial depths z₁, z₂ and z₃ contributes A z₁ z₂ z₃ / (3 fx fy) cubic mm. Summation over an oriented closed solid cancels the empty space between the camera and the food.

`in_frame_g` and `outside_g` preserve framing losses separately, without rescaling the visible image to the full mass. Tiny residuals can come from floating-point geometry. `behind_other_food_center_g` reports the mass in pixels where another ingredient is frontmost at the center. That is a visibility proxy, especially at object boundaries. Use only target ingredients for meal totals. For example, multiply a target's gram map by its `per_100g.protein_g / 100` then sum across ingredients for a protein map. Map tests cover subpixel solids, occlusion, camera clipping, a half-cropped object and conservation when resolution changes.

Every piece also has its own sparse gram map. An entire patty can have zero visible surface pixels and still contribute its full mass. `part_id` refers to both the `object_id` mask and the transform in `solids.npz`. `part_visible_pixels` counts frontmost center hits, including zero. `part_in_frame_g` and `part_outside_g` measure the material inside and outside the field of view. `part_ingredient_id` gives its nutrient lookup key. For example, read all mass projected into a particular region including layers behind the front surfaces.

```python
with np.load(folder / "mass.npz") as m:
    row = part_id - 1
    begin, end = m["part_offsets"][row:row + 2]
    idx = m["part_pixels"][begin:end]   # flat y * width + x
    grams = m["part_grams"][begin:end]
    in_region_g = grams[region_mask.ravel()[idx]].sum(dtype=float)
```

The writer projects one tight window per piece. Validation reconstructs every dense ingredient field independently from the sparse rows, checks sorted unique addresses, and compares each row to its mesh volume and density including any cropped mass. Sparse fields are losslessly compressed float32 values with float64 totals.

### Pizza, partial pies and crusts

Use `--recipe pizza --menu cheese|margherita|pepperoni|slice` on a plate or board. The full pizza has six or eight cuts with uneven angles. Some or all slices can remain. The single-slice option cuts a larger pizza. A shared pre-cut coordinate field lets a single pepperoni round be divided by the knife. The slice solids follow the plate after cutting. Oven heat, steam pockets and browning are procedural approximations. Sauce, melted mozzarella and pepperoni are closed meshes over the crust. Oil on the Margherita flows between triangles using area-weighted volume fluxes. Each piece records the simulation's poured volume and its final meshed volume. Only the latter counts toward nutrition.

`solver.slices` lists each wedge's part IDs, angle, grams and removable outer crust ID and weight. The rim denotes the outer 70.9% of the nominal rim width rounded to the nearest mesh ring. It contains dough only. The topping IDs stay separate. Validation rejects any unassigned or reused food pieces and recomputes the mass of each slice and its crust.

### Batch recipes and cooking losses

For a single USDA food, `fdc_id` is the integer reference. A homogeneous batch has `fdc_id: null` and a `recipe.components` list with the source numbers, descriptions, nutrient vectors, ratio by mass, input grams and retained grams. For example, a 172 g batch made from 100 g of bread flour, 67 g of water, 2 g of salt, 1 g of dry yeast and 2 g of olive oil can lose 22 g of water. This gives 150 g of dough with the same modeled 381.93 kcal as the inputs. Every portion contains those components in proportion to its finished mass. Evaporation can only remove added water. The method holds dissolved minerals and all tracked nutrients constant and omits fermentation chemistry.

```python
dough = scene.mixture("Pizza dough", {168896:100, 174158:67, 173468:2, 175043:1, 171413:2},
                      density=.375, water_loss=22)
```

Archived Blender objects use zero for the single-food ID on a mixture and carry all component IDs in `recipe_fdc_ids`. The validation pass recomputes the yield, raw nutrient sums and retained masses against the source table independently. Nested or heterogeneous ingredients should instead have separate geometries and IDs.

### Detect pieces that could tip

The packing audit integrates signed tetrahedral volumes and moments to find the projected center of mass of each body, including the weight of any bonded coating. Downward and upward triangles from distinct bodies are clipped against each other in XY and against a 0 to 0.8 mm clearance interval. The resulting contact polygons form a convex support hull. Coincident vertices are merged at 0.00001 mm for stable orientation tests. If a body over 0.25 cc has its center more than 1 mm outside the hull, it is flagged in `packing.balance`. An independent grid estimate with 32 horizontal directions remains in `packing.balance.grid`, including examples where the two checks disagree. This diagnostic distinguishes an unsupported overhang from a bridge resting on two edges. It does not model adhesion, a counterweight on top, interlocking parts, or side forces. Use it to find scenes for closer inspection. The separation and interpenetration gates run independently.

### Full servings and leftovers

Use `scene.json` → `portions` to select all the ingredients in a natural unit, even when another object hides them or they extend outside the frame. For pizza a unit is a slice. For a burger the sandwich and its fries are independent. A toast portion can omit its bread, avocado or egg yolk. Other recipes use each main ingredient as a unit. Each main food solid belongs to exactly one unit. `portion_id` in both `ground_truth.npz` and `depth.npz` records the first visible unit at that grid's resolution. Zero means no visible primary food. Secondary plates are excluded.

```sh
python portions.py /path/to/capture --list
python portions.py /path/to/pizza --units 1 2 --leave crust
python portions.py /path/to/burger --units 1 --leave bun
python portions.py /path/to/toast --leave yolk
```

These report modeled nutrition for the selected food and the remainder. Use `--exclude` for specific one-based part IDs. Named omissions remove whole pieces, including sesame seeds with the bun. The pizza rim excludes neither interior dough nor toppings. These are possible choices, separate from the photographed portion and independent of whether a person would actually eat them.

### Measure a portion offline

```bash
python portion_review.py /path/to/validated/camera/set /path/outside/repo/portions.html
```

Open the HTML directly in a recent browser with compressed stream support. Pass either a single validated capture or a folder of matching views of one arrangement. Draw a loop to include pixel centers inside the loop and integrate all layers of the primary serving. The whole-serving controls show whole portions, including pieces outside the frame. A lasso or ingredient selection returns to measuring the projection in frame. Tap a piece or select an ingredient to isolate it. Change the camera angle to track the selected piece. The photo contains physical blur while the projection uses a sharp pinhole. In this viewer, *Covered* includes occlusion by other pieces of the same ingredient, so its value can exceed the cross-ingredient metric in `mass.npz`. It only considers food occluders and excludes vessels. The file embeds the original JPEG, byte-shuffled sparse rows and object mask. It runs locally without a server. The optional Node test checks hidden pieces, non-target servings, round-trip compression and adjacent lasso masks.

### Flexible food and sauces

The pancake generator ties edge thickness, vapor outlets and griddle browning together, informed by [experiments on pancake formation](https://www.ucl.ac.uk/brain-sciences/news/2016/feb/understanding-physics-pancakes-save-sight). Each layer bends over the stack beneath it. A pat of butter, a pour of maple syrup and fruit vary by seed. For syrup the simulator evolves a gravity-driven height field with conservative face fluxes, cubic mobility, a curvature term and a spreading threshold. See [viscous thin films](https://www.mis.mpg.de/pattern-formation-energy-landscapes-scaling-laws/viscous-thin-films) for the underlying approximation. The coefficients and timescale are hypotheses. The height field cannot model airborne drops, undercuts or absorption by a porous pancake. Pan oil and syrup use a closed liquid mesh and a thin coating approximation. Local thickness and internal ray angle set color attenuation by the Beer–Lambert law. The upper interface reflects according to its index of refraction. The lower one approximates optical contact with the support. This ignores lateral ray offsets and secondary reflections, especially for deep pools. The attenuation and thickness range are in each part's `coating` record. The ground-truth passes see the upper interface even where the food beneath it is visible.

The scene manifest distinguishes poured, simulated and meshed volumes. A small amount can fall below the geometric contour cutoff. Only the closed mesh contributes to the portion labels. Tests check flow direction, volume preservation, holes and boundary closure.

### Sensor sampling

Use `--photosites` with either command for a separate path-traced exposure at twice the requested width and height. Each RGGB photosite then samples its own radiance footprint, including a rolling row time. A diffraction-core approximation and small residual transverse color shift precede the mosaic. The default preview interpolates the same site locations from an exposure at the final image dimensions. Both paths retain `bayer12`, the doubled intrinsics `K` and `row_center_s` in `sensor.npz`. Row centers are relative to frame midpoint. The processing stage uses edge-aware demosaicing, then downsamples to the requested dimensions. The simulated site pitch depends on the requested resolution and active area. The phone ISP and hardware pixel layout are approximations. The sharp geometry, dense mass and native depth stay at their original resolutions in either mode.

### Holding the meal constant while changing the setting

For standalone renders `--setting counter|island|table|nook` selects a kitchen run, an island, a dining table or booth seating. `--light window|sunlit|pendant|evening` controls the light sources. Independent random streams handle room construction, lighting and tableware. Changing the room and light leaves the recipe, vessel dimensions, food placement and mid-exposure camera pose fixed for a seed and view. Exposure and motion integration can vary with the illuminant. The scene records the full-scale opening and lighting fixtures used by Cycles.

### Incidental food

`--context clear|place|busy|shared` controls the tabletop. The clear condition removes near props. The other conditions sample folded linen, cutlery, ceramic cups, plain or ribbed tumblers, a grinder, a utensil crock, storage jars and other servings. On the smaller plates these can include scored rolls, cut citrus and apples. Citrus pulp and rind use separate meshes and nutrient records. Beverage volume follows the vessel taper and fill level. Jam, syrup, salsa and ketchup can appear in their own ramekins. A separating-axis test keeps oriented prop footprints apart. The target meal is generated first, independently of this stream. Incidental food is modeled with closed solids and USDA labels and appears in `mass.npz`. Each placement records the associated ingredient IDs in `context.props`. Only entries with `target: true` count toward the meal. A glass or vessel can cover a food in the first-hit masks. The ingredient volume still projects through that container in the dense mass bundle.

The kitchen run has a separate random stream. Its optional appliances include a two-slot toaster and a kettle with a water gauge. The placement bounds include the controls, rear cable space, hob and any second place setting. The paper towel can unwind at the edge and the potted plant uses branching stems and translucent leaves. These incidental fixtures have non-food object IDs. Their placements in millimetres and yaw in radians are recorded in `context.fixtures` and the rear counter reference in `lighting.rear`. Placement rejects intersecting footprint bounds. Appliance and plant details are visual geometry, without soft-body collision or electrical simulation.

Use `--context shared` to set another place at the same table. The second serving is cooked separately, from a different seed. Its geometry, nutrition and camera projection are retained even if some or all of it is out of frame. In the RGB and depth labels, `serving_id` indexes `scene.json` → `servings`. Zero means a nonfood surface, 1 always means the meal to log and the remaining IDs refer to individual nearby dishes, fruit or drinks. Duplicated ingredients across plates have distinct IDs. The support audit treats both meals independently. Inspect `guest_packing` or run `python packing.py --guest /path/to/frame` to recheck the neighboring plate. The replay's Servings layer shows the food to count in orange. The geometry matrix can include the other place setting with `python check_food.py --families supper berries --context shared`.

### Branching and irregular food

The supper plate introduces a seared salmon fillet with curved muscle seams, a scoop of mashed potato and individual broccoli florets. Each branching stalk, crown and cut face comes from the same scalar field. Meshing their union with a consistent tetrahedral grid prevents counting the junction between overlapping branches twice. The mass comes from the exported closed triangles. Floret placement favors support around the projected center of mass. Cooking oil and cracked pepper have separate IDs when present. Thin liquids and glass transmit a fraction of the direct illumination to approximate caustic transport, with full refraction along camera paths. A test checks volume and closure against a sphere and the analytic union of two intersecting spheres, including a resolution convergence check. These are numerical geometry tests. Vegetable growth, water content, fat and cooking changes still require real-world validation.

### Contact and clearance audit

The renderer saves the evaluated plate, bowl or cutting board in the support arrays of `solids.npz`, in world coordinates. Before tracing photons, an independent C++ rasterizer sweeps vertical lines through those surfaces and every target triangle on a 0.32 mm grid. It measures occupied volume, the union of food volumes, the part inside ceramic or wood, and the smallest vertical clearance under each part. The `packing` field records this audit. Keys in `pair_intersections_cc` are ingredient ID pairs, including overlaps between pieces of the same ingredient. Pair sums can double count three-way overlaps. The union calculation handles those explicitly.

To repeat at a finer spacing, run `python packing.py /path/to/capture --step 0.16`. Clearance is a diagnostic. The grid can miss small contacts, and a near-vertical contact offers limited support. A gap flag means the smallest sampled gap exceeds 1 mm for an object larger than 0.025 cc. The current generator rejects aggregate flagged volume above 1%, shared space above 0.3%, vessel intersections above 0.15% and volume integration discrepancy above 0.25%. These are screening thresholds. They do not establish static equilibrium, certify physical truth or alter nutrition totals. The exact triangle volume remains authoritative. Tests include touching boxes, gaps, multiple objects occupying one volume and deliberate damage.

The audit has concrete failure cases. In four caprese scenes (222–225), approximating mozzarella as spheres in the collision solver left one to three pieces per scene over 1 mm from the surface below. Switching to convex hulls removed those flags across ten sequential trials. During vertical deposition of larger toppings, the cost now favors an actual low contact patch. The 0.32 mm check is sensitive to the raster phase. In salmon scene 232 a rice grain flagged at that spacing had contact on both sides and the flag disappeared at 0.145 mm. The more expensive repeat is useful for investigating individual cases.

### Reproduction and resumption

Each capture records the generator digest, nutrient table digest, installed package versions, platform, CPU architecture and Git revision when available. A dirty checkout is identified explicitly. Source fingerprints include the generation and validation code. Studies, review pages and tests are separate from generation. The JSON file `VALIDATED` inventories the byte sizes and SHA-256 digests of all capture files after validation. The scene index stores the digest of that inventory. Re-running a suite verifies those files and checks the expected layout and view set before skipping. These checks detect accidental loss or edits. They are not signatures. Use `python validate.py /path/to/capture` to recheck the geometric and nutrient derivations. The output guards also apply to single renders.

### Multi-view and editable scenes

All requested `--views` of a seed and layout now share one geometry build, including a single settling simulation. Use `--blend` to keep a compressed, editable Blender scene per camera. It opens with the optics, lights, procedural materials and three shutter-motion keys used for the RGB exposure. The sharp label settings are installed afterward. Objects contain custom properties for the food name, ingredient ID, FoodData Central ID, target status and simulated grams. A flash exposure includes a separate editable `flash.blend` with the pulse timing and emission settings. The phone processing happens outside Blender. Recompute labels if you change any geometry.

The ground truth now includes separate world-space normals for flat triangle faces, interpolated shading and the material's relief input, plus Cycles' final normal. The positions in metres come directly from a geometry shader. The validator checks these positions for the target against independently unprojected axial depth. Material passes also include IOR, transmission, subsurface weight and subsurface scale in metres. The scale can be nonzero for a shader with zero subsurface weight.

Run `python archive_roundtrip.py` for a short CPU render exercise. Add `--gpu METAL` for the GPU path. It builds a two-view meal, renders the second view independently, compares depth, labels, transforms, geometry and dense mass, then opens the two saved Blender files and checks their active cameras and food records. The integration test uses a temporary directory and no external services.

### Diagnosing appearance

`python study_images.py --edge 720 --reference /path/to/allowed-angled-photos/*.jpg --candidate /path/to/captures/*/photo.jpg` reports means and standard deviations of exposure, color, edge and texture measurements at a common long edge. It preserves aspect ratio, accepts either orientation and refuses to upsample smaller references. Include `--report /path/to/report.json` to save aggregate numbers. Use comparable lighting, subjects, views and framing. Differences in composition affect every measure. These diagnostics do not assess realism on behalf of a viewer.

To compare camera processing revisions, run `python study_isp.py --captures /path/to/captures/* --reference /path/to/allowed-photos/*.jpg --out /path/to/new/replays`. The tool checks the seal, reuses each linear exposure, writes the new JPEG outside the source bundles and verifies whether the simulated 12-bit mosaic stayed identical. The comparison JSON records exposure checksums, code fingerprint, scene IDs, per-image statistics and aggregates.

For the guided log-luminance change, all 16 mosaics replayed exactly. With eight angled phone references and eight renders at a 720 px long edge, the average frame median luminance moved from 113.6 to 125.6 against 129.6. On a separate group of eight renders and eight other phone images, that measure went the wrong way, from 130.5 to 136.0 against 113.1. On this second group the average median channel spread moved from 31.3 to 35.2 against 35.5 and local RMS contrast from 14.9 to 13.4 against 13.8. These small, unpaired sets have different content. Preserve scene lighting variation and check viewer judgments separately.

### Cooked rice

The portion sampler integrates the actual stock of rounded, creased and occasionally broken grains. It selects the nearest cumulative mass around the requested value. Neighboring grains have correlated orientations and the optical model varies scattering, roughness and direct transmission with a simulated moisture index. A second diffuse transmission lobe captures through-grain light using the same pigment as the surface. Direct shadow transmission assumes two interfaces over a 1.8 mm mean path, with separate estimated extinction for brown and white rice. The recorded mix fraction supplements the first-interface PBR passes. The index is a relative recipe parameter. It is not a measured water fraction. See [water-dependent cooked grain rendering](https://www.sciencepg.com/article/10.11648/j.ajcst.20210401.13) for motivation. This implementation uses its own surface, quasi-static placement and Cycles shading. The exported nutrient labels always use the sum over the final solids. The grouped and mixed variants share those same solids.

### Yielding bases

Fruit and granola press into yogurt according to a column-load proxy, a density and a compliance setting. The depositor stores both the bottom envelope of these solids and the highest supporting surface. A constrained, smoothed height solve redistributes the displaced yogurt to unconstrained regions. It preserves the initial grid volume to a numerical tolerance. The solver record also states the meshed volume after contouring. Only the latter supplies nutrition labels. This is a static approximation that cannot model a splash or the time history of mixing. Tests exercise equal-volume bases under two loads, a rigid stack over a soft bed and volume preservation.
