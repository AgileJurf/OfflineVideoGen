# Cloud 57 real audiovisual result — December 11, 2026

**Passed:** the Cloud simulator completed one real nine-second video-and-audio
job, including media validation. This is host evidence, not physical-iPhone
acceptance. App revision: `00fad56da32bc677aa676c5f4e08ad0f1e7bf0dd`.

| XCTest case | Result | Elapsed |
| --- | --- | ---: |
| Install and verify real models | Passed | 496.801 s |
| Uninterrupted nine-second video with real audio | Passed | 1,716.074 s |

Both cases passed with zero failures under separate 1,800-second limits. The
generation case finished with 83.926 seconds remaining. Installation completed
190 model compilations: 168 base video, 18 attention overrides and four audio
partitions. The receipt and installation-journal hash matched between cases.
Generation reused those installed models; it did not download another set.

Video-engine elapsed time was **1,690.846 seconds**. Audio synthesis took
**23.166 seconds**; composition alone took 0.264 seconds. The generation journal,
including save and acceptance work, finished at 1,715.602 seconds with no recorded
pause, memory warning or model failure. All 168 expected video partition names
and all four audio partition names executed; all load/prediction begins had
matching ends. The decoder recorded `neodragon-streaming-owned-readback-v2`.

The runner used Xcode 27.2 (27B52), the iPhone 17 Pro Max simulator profile and
iOS 27.2 (24B8117). The host exposed 64 GiB RAM and 12 logical processors. All
recorded model compute requests were `cpuOnly`; GPU/ANE utilization was not
measured. All journal thermal samples were nominal. Generation consumed
2,365.272 process CPU seconds, which includes concurrent process threads and
excludes separate Core ML services.

Peak sampled process footprint was **1,932,178,048 bytes** (1.932 GB), during
motion. The process-lifetime peak reached 1,934,930,560 bytes. The stage windows
below use journal boundaries and can exclude inter-stage setup/readback; their
durations need not sum to the video-engine total. Peaks include event snapshots
and 0.25-second periodic samples, exclude separate Core ML services, and are not
proof of the instantaneous maximum. GB here means 1,000,000,000 bytes.

| Stage | Wall seconds | Peak sampled GB | Process CPU seconds |
| --- | ---: | ---: | ---: |
| first-image-text | 5.184 | 0.044 | 2.210 |
| first-image-diffusion | 56.302 | 0.319 | 117.006 |
| first-image-vae | 9.150 | 1.715 | 57.901 |
| image-conditioning | 1.128 | 0.333 | 5.719 |
| motion-text | 7.768 | 0.044 | 3.254 |
| motion-generation | 1466.445 | 1.932 | 1914.709 |
| video-decoder-and-encode | 143.891 | 0.957 | 209.371 |
| save-original | 0.432 | 0.547 | 0.575 |
| audio-generation-stage | 23.266 | 0.575 | 51.812 |
| audio-composition-and-save | 0.405 | 0.040 | 0.590 |
| post-composition-checks | 0.518 | 0.040 | 1.057 |

The first image completed four diffusion steps. Motion completed 27 generated
units with three evaluations each (81), plus the initial conditioned latent unit.
All 28 latent decoder units completed, producing 217 native decoded frames and
216 exported frames. The passed Cloud media checks recorded **216 decoded,
distinct frames at 512 × 320, 24 FPS, nine seconds**. A separate local read-only
inspection confirmed all 216 compressed picture payloads were preserved in the
combined movie. Both movie hashes match the Cloud evidence and delivery copies.
The silent original remains available alongside the combined copy.

Audio synthesis completed all eight steps and produced **396,900 stereo sample
frames at 44.1 kHz**. The combined file has one audio track. Cloud decoded-audio
RMS was 0.116365835. Local PCM decoding independently returned the same frame
count, finite samples, timestamps spanning 0–9 seconds, and RMS 0.116365835.
AVFoundation separately reports an 8.952109-second audio-track metadata duration;
the decoded PCM count and timestamps establish the stated coverage.

Local delivery files, retained in ignored `build/`:

- [Silent original](../build/QA-Build55/Deliverables/LocalFrames-Cloud57-9s-original.mp4)
- [Video with real audio](../build/QA-Build55/Deliverables/LocalFrames-Cloud57-9s-with-audio.mp4)

These are byte-identical copies of the exported XCTest movies. Physical-phone
Files/Photos export, playback and offline-radio acceptance remain separate.

The reviewer inspected original-video frames at 0, 4 and 8 seconds. The sailboat,
lake and sunrise subject remains recognizable. At 8 seconds the hull/sail is
darker; the distant shoreline and water are increasingly blurred/banded, and the
reflection is elongated/distorted. This is a three-frame subjective review,
not full playback or temporal scoring. The soundtrack has not been subjectively
listened to for audibility or relevance; RMS and coverage alone do not establish
sound quality. Distinct frames do not establish coherent motion or prompt adherence.

No speedup, visual-quality improvement, phone memory reduction, GPU/ANE or battery
claim is made. This simulator result does not resolve the historical physical
iPhone memory-pressure failures. Exact measurements, model/source identities,
artifact hashes and boundary definitions are in the
[measurement JSON](benchmarks/regression-build55/cloud-real-model-57-measurements.json).
