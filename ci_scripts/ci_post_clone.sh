#!/bin/sh
set -eu
# Xcode Cloud resolves pinned Swift packages itself. Models are installed by the app,
# never fetched as an implicit side effect of ordinary build or simulator test actions.
cd "$CI_PRIMARY_REPOSITORY_PATH"
test -f LocalFrames.xcodeproj/project.pbxproj
test -f LocalFrames/Resources/neodragon-manifest.json
test -f LocalFrames.xcodeproj/xcshareddata/xcschemes/LocalFrames.xcscheme
git rev-parse HEAD > LocalFrames/Resources/build-revision.txt
printf '%s\n' 'Local Frames: build and app tests only; real-model and iPhone inference remain separate validation gates.'

# The Cloud workflow editor discovers schemes from previously built revisions.
# This dedicated manual workflow can bootstrap the new opt-in plan through the
# already-discovered LocalFrames scheme. Only this temporary checkout changes.
if [ "${CI_WORKFLOW:-}" = "LOCAL FRAMES — Real Model 9s AV" ]; then
    cp LocalFrames.xcodeproj/xcshareddata/xcschemes/LocalFramesRealModel.xcscheme \
       LocalFrames.xcodeproj/xcshareddata/xcschemes/LocalFrames.xcscheme
    printf '%s\n' 'EXPLICIT REAL-MODEL TRIAL: staged installation, then one 9-second audiovisual job; 30-minute limit per case; production downloads required.'
fi
