# Cached launch benchmark

Run `tools/benchmark-launch.sh 5` from the repository root with Xcode, XcodeGen
and an iOS 27.3 runtime installed. Set `RUNTIME=26.5` for a matching installed
runtime. The script uses the simulator named `HomeRoll Bench <version>` and
replaces its HomeRoll installation. Reserve this device for synthetic data.
The regular app and the benchmark share a bundle ID.

The Release build defines HOMEROLL_BENCHMARK only for this command.
It opens PhotoGrid directly with five columns. A separate seed launch writes
220 monthly buckets of 1,000 items each and 1,000 numbered 256 × 256 JPEGs.
Each measured launch starts a new process with the same disk cache.
The OS file cache can remain warm. No Immich sign-in is needed.

- first_ms and full_ms start at benchmark app initialization. The main thread
  polls visible cell image assignments every 10 ms or later. This excludes
  pre-main launch, authentication, RootView and physical frame presentation.
- sweep_end_ms includes startup. The test advances one row after visible cells
  fill until at least 500 distinct IDs have appeared with an image. This is
  a paced traversal, not a gesture, frame rate or continuous scroll test.
- blank_samples counts polls with unfilled cells during traversal.
- decodes minus distinct counts repeated local decode attempts through
  warmup and loadStored up to the end of traversal.
- peak_rss_bytes is the process high-water mark at that point. Background
  metadata restoration may continue after the report.

To profile another launch after the script finishes, substitute the printed
simulator UUID for DEVICE and choose an unused output path.

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun simctl terminate DEVICE org.homeroll.app
xcrun xctrace record --template 'Time Profiler' --device DEVICE \
  --time-limit 8s --output build/launch.trace --launch -- org.homeroll.app
```

Use the trace to inspect call stacks. Compare timings without tracing using
the same simulator, cache size, host load and build configuration.

The benchmark also waits for all 220,000 assets to be published. restored_ms
is the first observed complete list, including batched rebuild delays.
final_peak_rss_bytes is sampled after both traversal and full restoration.
Run `tools/test-wall-clock.sh` to check timestamp parsing against the previous
formatter on macOS before comparing benchmark runs.
