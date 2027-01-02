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

This generates a dev scene from each of the six current families. Each scene has two camera views. The salmon scene also has two layouts. Change the start index for another batch. Add `--gpu METAL` on a compatible Mac. The CPU is the default. Hardware and renderer versions can change the exact pixels and the physics simulation. The reproducibility checks compare the recipe, transforms and camera parameters independently.

Use `--width 1440 --samples 96` for 1440 × 1920 imagery. The quick preview defaults to 768 × 1024. Width must be divisible by three. Full multilayer data takes much more room than JPEGs. The suite checks a conservative estimate before each scene and leaves 2 GiB free. Both are preflight checks. Monitor actual use for large runs. Restart with the same arguments to skip complete scenes. A partial folder is kept for inspection on failure. Move it before retrying that index. Use a new destination after changing the source or configuration.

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

Open blind.html before inspect.html. The first shuffles photos and renders at the same display size and collects a forced choice for each. It calculates scores in memory. It never sends results anywhere. The second switches among ten aligned render passes. For a formal test use previously unseen images, match meal type and framing, hide image provenance, randomize order, recruit independent viewers and record viewing distance. A small pilot cannot establish visual equivalence.

## Data contract

- `scene.json` contains the seed, recipe, layout, view, lighting, shutter trajectory, pinhole intrinsics in pixels, the camera-to-world transform in metres, parts, stable local object IDs, ingredients and totals. The camera axes are right, down and forward. Pixel centers are at half-integer coordinates. Volume uses a signed tetrahedral sum over each food mesh. Grams equal volume in cubic centimetres times the configured density. Nutrients are computed from the matching USDA FoodData Central record in the repository's SR Legacy table. Values are exact for the selected recipe model. Density, cooking loss and real nutrient content remain assumptions. The packed rice core and individual surface grains use different densities.
- `photo.jpg` is the processed handheld view. `rgb.exr` contains the linear path-traced exposure with finite aperture and shutter motion. `sensor.npz` stores the first simulated 12-bit RGGB exposure. The sensor model includes field falloff, photon shot noise, read noise, saturation, quantization, a registered burst approximation, local tone mapping, chroma smoothing, sharpening and JPEG encoding. The burst assumes perfect alignment. Sensor constants are experimental.
- `truth.exr` and `ground_truth.npz` describe the sharp mid-exposure geometry. Axial depth is in millimetres with zero for no hit. Normals are in world coordinates. Base color is linear. Roughness, metalness and coat are shader parameters. The ingredient mask gives the frontmost visible surface. The calorie map gives kcal per gram of the visible ingredient, independent of projected area. Summing that map does not give the calories in a meal. Background props have object IDs and contribute no meal nutrients.
- `depth.npz` contains a clean resampling, a degraded estimate in mm, validity, simulated confidence and adjusted intrinsics for a portrait 192 × 256 grid. Invalid sensor samples are NaN. This is a proxy for phone output. Absolute performance on real iPhone LiDAR remains unverified.
- `VALIDATED` means the structural, projection and arithmetic checks passed. It does not certify photorealism. Loose plate and board components use convex collision proxies and a temporary Bullet simulation. The yogurt and fish recipes use analytic support geometry and approximate food contact. Some surfaces can still overlap. None of these samples should be treated as a real weighed meal.
- Suite windows of 60 scene IDs assign the first 48 to train, the following six to dev and the last six to a held-out test set. Every view and rearrangement of a scene stays together. This experimental dataset is deliberately separate from the frozen real-world registry. Promoting it would require a new coordinated registry version and evaluation on independent real captures.

## Modeling references

The camera model takes inspiration from [Brooks et al. on sensor noise and processing](https://openaccess.thecvf.com/content_CVPR_2019/papers/Brooks_Unprocessing_Images_for_Learned_Raw_Denoising_CVPR_2019_paper.pdf). [Huang et al. describe synchronized RGB, depth and confidence](https://openaccess.thecvf.com/content/CVPR2025W/MAI/supplemental/Huang_Robust_6DoF_Pose_CVPRW_2025_supplemental.pdf). The references inform the model structure. Neither provides calibration for the generated scenes.

### Auditing volumes

New renders include `solids.npz`. Look up a part's `mesh` in `names`, then slice `vertices_m` by adjacent `vertex_offsets` and `triangles` by adjacent `triangle_offsets`. Triangle indices are local to each slice. Use `part_id` to look up the corresponding `local_to_world_m` homogeneous transform. Shared meshes have one copy and multiple poses. These solids cover food only. The background is identified in the pixel passes. The validator checks for open edges, inconsistent winding and non-rigid transforms and independently integrates oriented triangle area times centroid to recover volume. This checks the integrity of each simulated solid. It cannot detect every intersection between separate foods or verify the density assumptions.
