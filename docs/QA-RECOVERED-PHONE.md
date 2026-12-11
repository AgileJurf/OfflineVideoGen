# Recovered iPhone evidence — December 11, 2026

All three recovered journals identify **Local Frames 0.1.0 (52)**, source
`9986261678ecac0b832bf0c418b7ca8c729b0b98`, on a physical device. All requested
nine-second videos and ended with `cancelled` after an iOS memory warning.
They are historical failures, not Build 53 or current-build retests. No new
inference was run for this analysis.

The [technical summary](benchmarks/regression-build55/recovered-device-evidence.json)
records generation filenames, SHA-256 hashes, timings, stage completion and
memory trends. Raw journals remain in ignored `build/QA-Build55/RecoveredPhoneJournals`;
prompts and private phone identifiers are excluded from this report.

| Journal prefix | Sound requested | Elapsed / active / paused | Peak sampled app footprint | Warning stage |
| --- | --- | --- | --- | --- |
| `23C43D3F` | No | 1,445.154 / 845.425 / 599.729 s | 5,123,167,768 B | Video `decoder_stage_2`; displayed 27/28 |
| `8B622E16` | Yes | 24.112 / 24.112 / 0 s | 5,259,496,272 B | First-image `ssd_vae_decoder_up_blocks_3_resnets_1` |
| `F630300E` | No | 846.408 / 846.408 / 0 s | 5,141,894,704 B | Video `decoder_stage_1`; displayed 19/28 |

Active time subtracts recorded pauses and still includes model loading and
other overhead. `23C43D3F` paused for 18.441 seconds awaiting the foreground and
581.288 seconds for cooling; both pauses resumed. Peaks include every recorded
`phys_footprint` snapshot, not only the 0.25-second timer samples. They exclude
separate Core ML service processes. Process-lifetime peaks are recorded separately
because they can include earlier jobs.

Both video-decoder failures completed all four first-image diffusion steps,
81 motion evaluations and 28 motion latent units. At comparable decoder-unit
start boundaries after warm-up, memory rose by approximately **157.2 MB/unit**
and **158.1 MB/unit**, respectively (linear-fit R² above 0.9998). Build 52 updates
the visible unit label after completing a unit: the displayed 27/28 and 19/28
therefore correspond to active units 28 and 20. Neither journal proves a finished
encoded video.

The [Build 53 decoder change](NEODRAGON_DECODER_MEMORY.md), commit `cb7cd9a`,
already targets this retention mechanism: owned Float32 output/history and
local autorelease pools release prediction-backed wrappers before recursive
decoding or encoder suspension. The current decoder and encoder are identical
to that fix. Prior Mac tests verified a nine-second synthetic-latent export and
matching numerical output; they do not establish the fix's effectiveness on
the phone. These Build 52 trends are consistent with the old mechanism, but
cannot isolate the precise allocator ownership responsible.

The first-image VAE warning is a separate pressure path. Its sampled peak was
5.259 GB before image conditioning, motion, video decoding or audio generation.
The other two jobs also exceeded 4.8 GB during first-image VAE work and continued.
`NeodragonImageGraph`, `NeodragonFirstFrame` and `ModelRunner` are unchanged from
Build 52 in the reviewed current source. Existing image validation already avoids
an extra scalar copy of large activations. The Build 53 video-decoder fix does
not cover this path; its current recurrence and exact allocation cause remain
unconfirmed.

All three warnings led to the app's intended protective cancellation. None
contains an audio-start event or a completed-generation event. Requesting sound
in `8B622E16` did not reach synthesis: audio runs only after the original video
has been generated and saved.

The reported Build 53 nine-second failure still lacks a matching recovered
journal. Current physical-device acceptance remains pending for first-image
completion, complete nine-second decoding, playback/export and a separate audio
run. No inference source was changed during this evidence review.
