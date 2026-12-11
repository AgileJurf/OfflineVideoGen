# Build 55 reliability regression and real-model Cloud trial

Status: source changes and targeted Mac regression complete. Cloud Build 55 failed
during compilation; its configuration fix passed compilation in Build 56. The real-model test
then reached the Cloud command's 30-minute time limit during motion inference;
complete video/audio acceptance and release remain pending. Branch: `codex/reliability-build55`.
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

The plan requests a 90-minute timeout and no retries. Build 56 instead receives
a 30-minute maximum from Cloud's test command (see the observed-run notes below). Routine tests do not download
models. Current allowance before starting: 24h 49m available of the included 25h.
Cloud host memory, storage, model operation failures and timing will be recorded.
No physical-iPhone speed, quality, GPU/ANE or thermal claim follows from Cloud.

## Remaining acceptance gates

- Actual nine-second video + audio completion in Cloud: Build 56 timed out during
  motion unit 24 of 27. Installation passed; decoding and audio were not reached.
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
dedicated workflow and absent from ordinary builds. Build 56 compilation passed;
its runtime test subsequently timed out during active inference.
Build 55 displayed one minute of compute usage. The account usage page now
shows 12 minutes used and 24h 48m remaining in the included allowance. No completed nine-second output exists from that run.

## Corrected Cloud retry

Build **56** was observed running its post-clone stage for commit `693e8191de4d46615acfe22098bece0ca6d07826` on
the same dedicated workflow after correcting package testability. It is a test-only
run, not a new TestFlight release. Build 54 remains the last released build.

[Cloud retry](https://appstoreconnect.apple.com/teams/74071065-09b9-4ec3-892d-f3f4fd3eb8ab/xcode-cloud/products/0520A902-29E3-4557-8FD7-6AA8988BCCD7/builds/49fc5a6f-c8a9-4306-9a9f-fe09081048f1/summary)

Build 56 passed `build-for-testing` (30.4 s) and entered the real-model test action.
The observed Cloud `test-without-building` command passes
`-maximum-test-execution-time-allowance 1800`, overriding the plan's requested
5,400-second maximum. Thus the requested 90-minute allowance is not established
for this run; actual model progress and the outcome are still pending.

Apple's [test-plan documentation](https://developer.apple.com/documentation/xcode/organizing-tests-to-improve-feedback) confirms that the maximum test allowance
still applies when a test requests more time through `executionTimeAllowance`.
The 1,800-second value above is from this Cloud run's command, not an assumed
general limit for all Xcode Cloud workflows.

## Build 56 real-model outcome and next test boundary

The downloaded runtime log confirms the exact failure: **Test exceeded execution
time allowance of 30 minutes**. This was not a demonstrated unsupported Core ML
operation or memory-pressure cancellation. All model installations passed:
557.316 seconds for the base, attention variant and audio components, with 190
compile-phase operations (168 base, 18 replacements and four audio components).
The unchanged inference progressed through 23 complete motion units and into
unit 24 of 27 before termination. No decoded video or audio result was produced.

The next harness separates verified installation from the uninterrupted
production video-and-audio job. It retains the same inference and acceptance
checks, with no retries or weakened assertions. Excluding the measured installation
time may permit completion within Cloud's per-test limit, but decoder and audio
timings are unknown; this is not a promise of a pass. Periodic journal attachments
will preserve measurements if another hard timeout occurs.

The account showed **46 minutes used / 24h 14m available** after Build 56, within
the existing 25-hour allowance. No paid service or allowance upgrade was used.

## Additional UI and USB checks

Source review found that DEBUG UI fixtures reset shared UserDefaults. Fixtures
now use a UUID-specific defaults suite and an in-memory selected-tab binding;
ordinary launches retain their existing defaults and SceneStorage behavior.
The offline help also incorrectly said AI audio was unavailable. It now explains
the optional offline scene-audio trial and its limits. Expanded UI coverage checks
preference persistence/isolation, generation controls, help navigation and prompt
error recovery. A test-helper geometry defect made the Generate button impossible
to classify as visible; its bounds now exclude only other controls.

All app and test targets compiled and signed for arm64 iPhoneOS with local Xcode
16.4. This validates fallback code, not the newer Liquid Glass SDK. The USB
UI runner failed before test execution with sharing authentication error 12 /
response timeout. The first invocation also contained a mistyped selector; it
is not counted as a test pass. The correct test remains pending Cloud execution.
No local simulator or iPhone Mirroring was opened.

USB read-only file access recovered three historical Build 52 journals (see
[recovered evidence](QA-RECOVERED-PHONE.md)). A local safety copy preserves the
phone's existing library, creation preferences, custom styles and export history.
The standard defaults plist was absent and was not invented or overwritten.
Raw files remain ignored and are not published. No current phone inference
failure or success is established by the recovered historical journals.

A separate USB unit-test attempt exposed a confirmed development packaging
defect: dyld could not find the embedded VideoEngine package framework because
the app omitted `@executable_path/Frameworks` from its runtime search paths.
The app target now explicitly includes that standard path and inherited values.
The original failing log is retained. Recompilation passed, the corrected binary
contains the required runtime path, and all seven diagnostic tests passed on the
physical iPhone over USB (zero failures). Broader device unit/media tests are
now running. These fixture tests are not real AI generation.
This is distinct from the UI runner authentication failure and does not establish
an inference defect.
