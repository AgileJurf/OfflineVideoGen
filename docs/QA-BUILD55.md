# Build 55 reliability regression and real-model Cloud trial

Status: source changes and targeted Mac regression complete. Cloud Build 55 failed
during compilation; a targeted configuration fix is prepared. Real-model execution
and release remain pending. Branch: `codex/reliability-build55`.
Previous release: 0.1.0 (54), commit `a489c384f222d8881824bb9c65c109a980ef707f`.

## Confirmed defects and fixes

Five targeted checks failed against Build 54 source before changes:

1. Memory-warning cancellation lost the visible generation stage and category.
2. A partial audio-job failure could omit its actual error in Frame Lab.
3. A generic final error could overwrite the specific failing model partition.
4. One oversized malformed journal could prevent listing other valid journals.
5. A present but truncated soundtrack could pass media acceptance.

The reader now preserves stage, partition and audio errors, isolates unreadable
journals, and exposes requested duration and advisory memory headroom. Relaunch
restores the most recent job log as history without starting or resuming inference.
Save and audio-composition boundaries are journaled. Rare failure/memory events
are flushed to disk; frequent prediction events are not synchronously flushed.

Audio acceptance now decodes and checks stereo PCM coverage, finite samples and
timing, not just an audio-track header. A valid AAC passthrough export has a
1.952109-second track header but 88,200 decoded frames (two seconds); the initial
header-duration check falsely rejected it and was corrected before release.

Seven targeted native Mac component checks now pass: the five reproduced
failures plus positive controls using the existing real silent and real-audio
2-second outputs. No local iOS simulator was launched for Build 55. A sandboxed
AVFoundation attempt was blocked by media-service access; the same test outside
the sandbox passed. One harness invocation omitted required input arguments;
that harness error is not counted as an application defect.

Raw evidence: ignored `build/QA-Build55/BeforeEvidence/results.json` and
`AfterUnsandboxedEvidence/results.json`. New iOS tests cover nine-second fixture
media, full versus short audio, journal/relaunch recovery and repeated cold launch.
Fixture media validates encoding/orchestration only, not real AI generation.

## Dedicated nine-second audiovisual Cloud test

The user explicitly requested real inference in Xcode Cloud. The opt-in
`LocalFramesRealModel` scheme / `RealModel9sAV` plan uses the production installers,
existing verified weights, attention variant, Neodragon video engine, Stable Audio
Open Small, composition, library and Files export. It uses a fixed sailboat prompt,
Default style, seed 42, nine seconds, 512 × 320 and 24 FPS. It attaches original and
combined videos when available, journals and structural media evidence.

The test has a 90-minute timeout and no retries. Routine tests do not download
models. Current allowance before starting: 24h 49m available of the included 25h.
Cloud host memory, storage, model operation failures and timing will be recorded.
No physical-iPhone speed, quality, GPU/ANE or thermal claim follows from Cloud.

## Remaining acceptance gates

- Actual nine-second video + audio completion in Cloud: not yet executed.
- Build 53 nine-second physical-iPhone failure: cause still unconfirmed; lost journal.
- Nine-second audiovisual generation and repeated/offline/cancellation tests on
  iPhone 17 Pro Max: pending user participation.
- Subjective motion, prompt adherence, audio relevance and audible defects:
  pending review of an actual completed candidate output.
- No model-weight, sampler, precision or architecture changes; no speed or visual
  improvement is claimed. The active checkpoint is Qualcomm AI Research Neodragon
  (called Snapdragon by the user), not MOVD or a restored retired online helper.
- Image-to-video, continuation and unsupported native shapes remain unavailable.

## Build and release

Build number set to 55. Source syntax and project plist validate locally. Signed
archive, current-SDK unit/UI results, dedicated inference result, final Cloud usage,
commit and internal TestFlight status will be recorded here after execution.

## Cloud run initiated

Build **55**, workflow **LOCAL FRAMES — Real Model 9s AV**, was observed queued
for `codex/reliability-build55` after pushing `ac3f00a`. It has one iPhone 17 Pro
Max / iOS 27.2 simulator destination and no archive or distribution post-action.
The new real-model test passes a local compiler-only check; the final check has
no warnings. No local simulator is launched. Test execution/results are pending.

[Cloud trial](https://appstoreconnect.apple.com/teams/74071065-09b9-4ec3-892d-f3f4fd3eb8ab/xcode-cloud/products/0520A902-29E3-4557-8FD7-6AA8988BCCD7/builds/33bfe4b8-ea03-4fe6-985c-5b00542d002e/summary)

## Build 55 Cloud compilation failure

The test action failed before model downloads or execution. The downloaded
compiler log reports that `VideoEngine` was built without `-enable-testing`.
Xcode's optimized custom configuration uses SwiftPM release, which did not inherit
the project's `ENABLE_TESTABILITY=YES`. This is a test configuration defect, not
an observed AI inference failure. Both simulator architectures reported it.

The package now enables testability only when `CI_WORKFLOW` exactly matches the
dedicated test-only workflow. Optimization remains enabled; ordinary app builds
and signed Release archives retain their previous flags. Local package-manifest checks confirm the test flag is present only in the
dedicated workflow and absent from ordinary builds. Cloud retest is pending.
Build 55 displayed one minute of compute usage. The account usage page now
shows 12 minutes used and 24h 48m remaining in the included allowance. No nine-second result exists yet.
