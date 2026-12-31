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

## Timeline consistency

The seed run checks the actual UIKit grid at 3, 5 and dense column counts.
It compares column positions of the newest row at 512, 220,022, 220,023
and 231,167 entries. In the unfiltered library, a partial row belongs at
the oldest end of a multi-row grid. Collections keep their original layout.
The seed run also checks monthly duplicates, originals and edited uploads
that overlap local items, date ties and missing months. Each measured launch
checks all 220,000 ordered IDs against the viewer list and grid index after
the timing samples have been taken.

For a device run, compare these lines in the performance log after reopening
the app and after returning from the background. They contain counts only.

- `Library stats` reports Immich's photo/video totals and the timeline
  bucket sum. Stacks and partner sharing can give these different scopes.
- `Cache restored` records assets accepted from disk and the published list
  after a rebuild. A concurrent server response can replace cached data.
- `Grid` reports the expected bucket sum, unique server assets, duplicate
  IDs skipped, reserved slots for unloaded months, displayed local items,
  suppressed local overlaps and total grid cells. For each snapshot,
  `cells = server + placeholders + local`.
- `Timeline refreshed` records the published counts after a server refresh.
  Missing months can still be filled on demand.
