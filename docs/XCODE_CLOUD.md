# Xcode Cloud

The public source repository is [AgileJurf/OfflineVideoGen](https://github.com/AgileJurf/OfflineVideoGen). The shared scheme is **LocalFrames**, the project is **LocalFrames.xcodeproj**, and the app bundle ID is **com.agilejurf.localframes**.

## Current regression workflow

Reuse **LOCAL FRAMES — Liquid Glass Development** with manual branch selection,
clean Analyze, Test, Archive and internal TestFlight distribution. Build **59**
at `f879b7b48d331111c38100f3820b7b757c08456c` passed with Xcode 27.2 (27B52),
iOS 27.2 and one iPhone 17 Pro Max simulator: **87 passed, eight skipped, zero failed**.
All 11 UI tests, Analyze, Archive and internal distribution passed.

Branch: `codex/reliability-build55`. Final observed account usage December 11:
**1h 57m used / 23h 3m available**, within the included 25h, resetting January 3.
No additional compute was purchased. The separately requested real-model Cloud
57 trial completed genuine nine-second video with audio; see
[measured result](QA-CLOUD57-REAL-AV.md). It is not physical-iPhone acceptance.

[View existing builds](https://appstoreconnect.apple.com/teams/74071065-09b9-4ec3-892d-f3f4fd3eb8ab/xcode-cloud/products/0520A902-29E3-4557-8FD7-6AA8988BCCD7/groups)
requires account access. See [internal distribution and device checks](TESTFLIGHT.md)
and the [current QA report](QA-BUILD55.md).

## Historical initial setup — do not recreate the existing workflow


Apple's [first-workflow instructions](https://developer.apple.com/documentation/xcode/configuring-your-first-xcode-cloud-workflow) start in Xcode. Browser sign-in to Apple Developer or App Store Connect does not configure Xcode's Accounts settings.

1. Sign in to the enrolled Apple Developer account in Xcode → Settings → Accounts.
2. Select that team under Signing & Capabilities for LocalFrames, LocalFramesTests, and LocalFramesUITests. Automatic signing is already enabled.
3. Commit and push the project, shared scheme, and package lockfile.
4. Choose Product/Integrate → Xcode Cloud → Create Workflow. Authorize the new repository and create or select this app's App Store Connect product.
5. Configure a **Test** action for the LocalFrames scheme on an available iPhone simulator. Use the current stable Xcode environment. Add an **Analyze** action if desired. Run on changes to `main`.
6. Start the workflow and inspect both build-for-testing and test results in App Store Connect. Do not treat a queued run or successful build-only action as passing tests.

The `ci_post_clone.sh` hook verifies required project resources. Ordinary cloud builds do not download production model weights or attempt full diffusion. Test fixtures are bundled or generated at runtime, since Xcode Cloud's test phase is separate from its source checkout.

The internal beta is for real-device inference validation. No external TestFlight group or App Store submission is configured.

## What cloud tests establish

They cover compilation and application/supporting-code behavior on Apple's hosted simulator. They cannot prove iPhone GPU or Neural Engine performance, available memory, battery use, or thermal behavior. See the [validation gates](VALIDATION.md).

## Explicit real-model integration test

The shared **LocalFramesRealModel** scheme selects **RealModel9sAV**. It uses
an optimized `CloudInference` build configuration. The dedicated workflow also
enables SwiftPM package testability (project-level testability alone is not
inherited by optimized packages);
production Release configuration and inference math remain unchanged. This plan
selects two ordered, nonparallel real-model cases with an explicit download/run
opt-in. Ordinary LocalFrames tests skip these cases and never fetch weights. A
third opt-in case can use already-installed physical-device models; it is not
selected by the Cloud real-model plan.

The test installs the bundled, SHA-256-pinned base, attention and audio packages
using the production installers in a disposable test sandbox. It then requests
one **9-second, 512 × 320, 24 FPS, seed 42, Default-style sailboat** video and
prompt-conditioned Stable Audio Open Small soundtrack through the production
engine, job orchestration, library and export paths. No generated-frame or audio
provider is mocked. The original video is attached before audio starts.

Acceptance checks decode 216 frames and the complete stereo soundtrack, detect
an entirely static output, verify unchanged compressed pictures after composition,
and reopen/export library records. Successful structural checks do not establish
visual quality, synchronization or iPhone performance. Human review remains required.

The plan uses two cases, each capped at **1,800 seconds**, without retries:
`test01InstallRealModels` installs/verifies the pinned archives and writes an
atomic receipt; `test02NineSecondVideoWithRealAudio` requires that matching receipt
and runs one uninterrupted production AV job. Cloud 56's command imposed the
30-minute maximum despite a former 90-minute plan request; separating installation
from generation avoids consuming the inference case's budget with downloads.
It does not alter the model or split generation into artificial successes.

Cloud 57 passed installation in 496.801 s and generation/media acceptance in
1,716.074 s. Runtime/model failures remain failures, not skipped success.
Attachments retain environment, journals, original/combined MP4s and measurements;
bounded periodic snapshots also preserve progress if a hard timeout occurs. The
owned test sandbox is cleaned afterward. No user data is used. Apple's
[test-plan documentation](https://developer.apple.com/documentation/xcode/organizing-tests-to-improve-feedback)
explains timeout limits. Cloud remains a functional simulator test, not a physical
GPU/ANE, memory, thermal or battery benchmark.

The manual **LOCAL FRAMES — Real Model 9s AV** workflow is test-only, with one
simulator destination and no archive/distribution or automatic trigger. During
post-clone, this exact workflow name aliases the new scheme to the previously
indexed `LocalFrames` scheme in its disposable checkout; other workflows are
unchanged. This bootstraps the plan before Cloud has indexed the new shared
scheme. The normal regression/release workflow remains lightweight and separate.
