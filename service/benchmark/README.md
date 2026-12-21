# Camera depth benchmark

This is a local research tool. It never calls a scan service or uses a key. Run outside the app bundle and outside git. The optional download step fetches only the public dataset. Keep the images, learned features, model package and intermediate output outside the repository. Only the fitted parameters and training centroid belong in the app.

The fixed [Nutrition5k](https://github.com/google-research-datasets/Nutrition5k) split uses 549 training plates, 60 development plates and 156 dishes from the official RGB test partition. The IDs in split.json are a subset of Nutrition5k, Thames et al., Google Research, CVPR 2021, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The experiment converts RGB frames to JPEG at quality 80 and retains the raw sensor depth separately. Capture timestamps are separated by at least 120 seconds. This reduces the risk of incremental plates appearing in different splits. A cafeteria rig and its plating patterns are a limited test of handheld scanning.

The fixed rig normally encodes ten units per millimetre. A few public files store the same table distance directly in millimetres. `depth_units.py` recognizes those frames using the depth image alone. Regenerate cached depth features and samples when comparing with older runs. The conversion applies only to this public rig. The iPhone reads calibrated depth from AVFoundation.

## Reproduce on Apple silicon

Use Xcode, macOS 14 or later and Python 3.11 with numpy, scipy, scikit-learn, opencv-python and Pillow. The tests do not need the dataset. From this directory run the following in an isolated shell.

```sh
python3 -m unittest test_depth
BENCH="$PWD"
WORK=$(mktemp -d)
cd "$WORK"
python3 "$BENCH/fixtures.py"
```

Download Apple's [Depth Anything V2 Small](https://huggingface.co/apple/coreml-depth-anything-v2-small) F16 mlpackage to the new working directory. Use the unquantized F16 variant, with weight.bin SHA-256 fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed.

```sh
xcrun coremlcompiler compile DepthAnythingV2SmallF16.mlpackage .
swiftc -O "$BENCH/Features.swift" -o extract-models
./extract-models > timing.txt
python3 "$BENCH/extract.py"
python3 "$BENCH/evaluate.py" dev
# Freeze model and prompt decisions before scoring the reserved plates.
python3 "$BENCH/evaluate.py" hold
```

Use a new directory if any input, image processing or model changes. Timing columns give file, relative-depth milliseconds including decode and buffer copy, Vision milliseconds and feature count. These measure the host CPU/GPU/Neural Engine configuration. iPhone capture, thermal behavior and shutter latency require separate device tests.

## Read the output

The evaluator fits kernel ridge regression on training plates. Five-fold training errors choose regularization by nutrient. Vision uses revision 2 feature prints. RGB adds local color and texture statistics. Mono uses relative depth from a single image. Sensor uses the paired Intel RealSense map with 10,000 units per meter. Absolute depth thresholds depend on this rig. Never use them directly as an iPhone calibration or convert relative depth into grams.

The reported errors are mean absolute differences in grams of edible mass, kcal and grams of protein, carbs and fat. The priors files contain rounded predictions only. A paired model experiment should feed just the predicted scalar for that image, with the same photo and prompt in each arm. Keep truth, dish ID and all other metadata out of requests. Report missing results separately. Verify unseen angles, plates, light, cuisines, leftovers and labels before using any weight model for real meals.

## Optional iOS simulator check

The default simulator graphics backend can produce an empty depth map. The benchmark uses CPU inference on the simulator and rejects constant or nonfinite maps. This never changes the app's simulator camera. To check a small separate sample, set SIM to an existing booted simulator and SAMPLE to an absolute directory containing the compiled model and an img subdirectory of public JPEGs. Leave features empty to prevent cached results from skipping inference.

```sh
xcrun --sdk iphonesimulator swiftc -O -target arm64-apple-ios17.0-simulator \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" "$BENCH/Features.swift" -o "$WORK/sim-extract"
xcrun simctl spawn "$SIM" "$WORK/sim-extract" "$SAMPLE"
```

Compare the output with the same inputs on the host. A successful exit alone does not check the spatial agreement of the maps.

## Replaying the Fast comparison

`fast-trial.mjs` preserves the v3 one-call prompt, compact schema and optional portion input outside the live Worker. It has no networking or key access. In a private test harness, intercept the offline candidate's plain Fast request for an unmasked public fixture. Pass that JSON body, a supported model name and optionally the corresponding rounded weight from the priors file to `fastTrial`. Omit the weight for the paired control. Use `expandTrialResult` on the decoded meal before the existing formatter. Keep the same model and image for tests of the weight signal. Live API use incurs charges and is separate from the offline checks.

The measured-depth variant on the 156 overhead test dishes reduced mean calorie error with Sol from 87.0 to 67.7 kcal on 155 paired answers. Different views can reverse that benefit. Validate every camera geometry independently before enabling a hint. This research result used the original fixed-rig estimator. The mobile calibration below is a separate model and needs its own evaluation.

## Reproduce the mobile calibration

From the same temporary directory after the Vision step, run the following commands. The output file must not exist yet.

```sh
OPENBLAS_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1 python3 "$BENCH/fit_portion.py"
cmp MealMass.swift "$BENCH/../../MacroScan/Services/MealMass.swift"
```

The fitting script checks the training IDs against the fixed split. It runs the app's Swift geometry code on sampled RealSense frames, approximating a 465 px focal length for the 640 px rig. It selects ridge regularization and relative feature weighting with five folds on the training set, regresses square root of mass, then folds normalization into the coefficients. The reference vector is a unit training centroid. It rejects incompatible feature prints, including nearly constant outputs observed in the simulator. Compare numeric tolerances if switching toolchains.

Check actual iPhone focal length, alignment, coverage, capture latency and weighed portions before rollout. Rig results do not validate transfer to handheld LiDAR. Include tilted plates, nonstandard containers, cutlery, leftovers, glare and poorly lit meals. Check that flash, lens switching, interrupted shots, masks and barcode scans retain their ordinary behavior. Keep the data credit in the application bundle.

## Reproduce the camera refinement

Use a fresh working directory and the Python environment above. Only the
optional fetch step uses the network. No provider, image-generation model,
monocular model or key is needed. The input is the public Nutrition5k data
credited above. Run the first line from the repository root.

```sh
ROOT="$PWD"
BENCH="$ROOT/service/benchmark"
WORK=$(mktemp -d)
cd "$WORK"
swiftc -O "$BENCH/CameraStudy.swift" "$ROOT/MacroScan/Services/PortionMeter.swift" \
  "$ROOT/MacroScan/Services/MealMass.swift" -o camera-study
python3 "$BENCH/fit_camera.py" --fetch > ids.txt
./camera-study --features < ids.txt
VECLIB_MAXIMUM_THREADS=1 OPENBLAS_NUM_THREADS=1 python3 "$BENCH/fit_camera.py"
cmp CameraMass.bin "$ROOT/MacroScan/Images.xcassets/CameraMass.dataset/CameraMass.bin"
python3 "$BENCH/fit_camera.py" --samples | ./camera-study > comparison.csv
```

Training uses 1,366 eligible dishes in the official RGB training partition.
The fixed confirmation group contains 246 different plates. Their capture
times are separated from training by at least two minutes. Neither the
original development nor test plates are training inputs. Vision revision 2
and the 52 Swift depth features are standardized with training statistics,
clipped at four standard deviations and quantized to signed bytes. Kernel
ridge regression estimates the square root of grams. Two Gaussian kernels
and their product allow the depth profile to mean different things for
different foods. The binary contains the normalization, coefficients and
quantized centers. The app keeps its original estimate for weak matches,
large disagreements or a missing model. It never promotes a rejected depth
capture to a measured portion.

Each output row has dish ID, original estimate and revised estimate in grams.
Empty estimates mean the physical or appearance gate rejected the sample.
Join the third field of the public metadata CSVs by dish ID **after**
prediction for reference mass. On the reference Mac, 194 of 246 qualified,
with mean absolute error of 39.01 g before and 34.59 g after. Toolchains,
JPEG codecs and Vision backends can change the output. Calorie error depends
on the separate food estimate and the Worker's reconciliation rules.
Matched cafeteria captures cannot establish the same accuracy on a real phone.
