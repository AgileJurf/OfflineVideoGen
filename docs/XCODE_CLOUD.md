# Xcode Cloud

The public source repository is [AgileJurf/OfflineVideoGen](https://github.com/AgileJurf/OfflineVideoGen). The shared scheme is **LocalFrames**, the project is **LocalFrames.xcodeproj**, and the app bundle ID is **com.agilejurf.localframes**.

## Current regression workflow

Reuse **LOCAL FRAMES — Liquid Glass Development** with manual branch selection,
clean Analyze, Test, Archive and internal TestFlight distribution. The latest
recorded run is Build 53 at `cb7cd9a`, using Xcode 27.2 (27B52), iOS 27.2 and an
iPhone 17 Pro Max simulator. Analyze/Test/Archive/distribution passed; 61 tests
passed and five model-fixture tests were skipped.

The candidate branch is `codex/regression-2026-12-10`. Before another Cloud run,
restore App Store Connect access and verify the current included compute-hour
allowance. The last recorded allowance predates the December reset and cannot
establish today's availability. No new Cloud build has been triggered for this
regression while access is blocked. Do not buy compute or duplicate the app.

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
