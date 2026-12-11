# Xcode Cloud

The public source repository is [AgileJurf/OfflineVideoGen](https://github.com/AgileJurf/OfflineVideoGen). The shared scheme is **LocalFrames**, the project is **LocalFrames.xcodeproj**, and the app bundle ID is **com.agilejurf.localframes**.

## Current regression workflow

Reuse **LOCAL FRAMES — Liquid Glass Development** with manual branch selection,
clean Analyze, Test, Archive and internal TestFlight distribution. Build **54**
at `a489c384f222d8881824bb9c65c109a980ef707f` passed with Xcode 27.2 (27B52),
iOS 27.2 and one iPhone 17 Pro Max simulator: **72 passed, 5 skipped, 0 failed**.
Analyze, archive and internal distribution passed. Displayed usage was 11 minutes.

The Build 55 candidate branch is `codex/reliability-build55`. Before its run,
App Store Connect showed **24h 49m available, 11m used**, resetting January 3.
No additional compute is purchased. The user requested an explicit real-model
nine-second video-with-audio test; this is separate from routine fixture tests.

[View existing builds](https://appstoreconnect.apple.com/teams/74071065-09b9-4ec3-892d-f3f4fd3eb8ab/xcode-cloud/products/0520A902-29E3-4557-8FD7-6AA8988BCCD7/groups)
requires account access. See [internal distribution and device checks](TESTFLIGHT.md)
and the [current QA report](QA-2026-12-10.md).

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
selects one real-model XCTest and sets its explicit download/run opt-in. Ordinary
LocalFrames tests skip that test and never fetch weights.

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

The plan enables XCTest timeouts and caps the test at **5,400 seconds** (90 minutes),
with no automatic retries. Memory warnings cancel the worker; normal thermal
protection remains enabled. Runtime capacity and model installation failures are
reported as failures, not skipped success. Test attachments retain environment,
installation/generation journals, original/combined MP4s and media measurements
when those stages are reached. The test sandbox is then removed; no user data is used.

Apple documents test-plan timeouts in [organizing tests](https://developer.apple.com/documentation/xcode/organizing-tests-to-improve-feedback).
A [developer-forum report](https://developer.apple.com/forums/thread/761405)
describes a 120-minute total Cloud build limit; this is a reported service limit,
not an assurance that the model can finish within it. Cloud remains a simulator
functional test, not a physical iPhone GPU/ANE or memory/thermal benchmark.

The manual **LOCAL FRAMES — Real Model 9s AV** workflow is test-only, with one
simulator destination and no archive/distribution or automatic trigger. During
post-clone, this exact workflow name aliases the new scheme to the previously
indexed `LocalFrames` scheme in its disposable checkout; other workflows are
unchanged. This bootstraps the plan before Cloud has indexed the new shared
scheme. The normal regression/release workflow remains lightweight and separate.
