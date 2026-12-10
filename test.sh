#!/usr/bin/env bash
# Run the logic tests (the pmset parsing). No signing, helper or app needed.
# Requires: Xcode and xcodegen (brew install xcodegen).
set -euo pipefail
cd "$(dirname "$0")"

xcodegen generate
xcodebuild test \
  -project Restless.xcodeproj \
  -scheme RestlessTests \
  -destination 'platform=macOS' \
  -derivedDataPath .build \
  CODE_SIGN_IDENTITY=- \
  CODE_SIGNING_REQUIRED=NO
