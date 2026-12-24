# SilentHelp for iPhone

Native iOS app (SwiftUI, iOS 17+), a keyboard extension, and `SilentHelpCore`, a Swift port of
the Python layer-1 detector (`layer1.py` + `context_signals.py`) kept at 100% parity.

## Build

```sh
ios/tools/bootstrap.sh            # downloads XcodeGen into ios/tools/bin, generates the project
# after editing ios/project.yml:
ios/tools/bin/xcodegen/bin/xcodegen generate --spec ios/project.yml
open ios/SilentHelp.xcodeproj
```

## Test

```sh
# Core detector + parity (must stay 100%)
cd ios/SilentHelpCore && swift test

# App
xcodebuild test -project ios/SilentHelp.xcodeproj -scheme SilentHelp \
  -destination 'platform=iOS Simulator,name=iPhone 17e' CODE_SIGNING_ALLOWED=NO

# Exported bundle / fixtures are up to date with the Python detector
ios/tools/check_export.sh
```

## Re-export the detector data

After changing `layer1.py`, `context_signals.py`, the keyword databases or
`ios/tools/parity_extra.json`:

```sh
/Library/Frameworks/Python.framework/Versions/3.14/bin/python3 ios/tools/export_layer1.py
ios/tools/check_export.sh        # exits 1 and lists stale files if anything differs
```

The export is byte-reproducible (it re-runs itself with `PYTHONHASHSEED=0`). It writes
`SilentHelpCore/Sources/SilentHelpCore/Resources/{layer1_bundle.json,system_words.txt}` and
`SilentHelpCore/Tests/SilentHelpCoreTests/Fixtures/{parity,prep,raw}.json`; commit them together
with the Python change.
