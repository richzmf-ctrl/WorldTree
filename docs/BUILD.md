# Building from source

## Windows exe (Windows, Linux or macOS with the .NET 10 SDK)
```
dotnet test tests/WorldTree.Tests                     # 56 tests; WT_LIVE_TESTS=1 adds live Wikidata tests
dotnet publish src/WorldTree.Desktop -c Release -r win-x64 -o dist/win-x64
dist/win-x64/WorldFamilyTree.exe --smoke-test         # Windows only; writes smoke-test.log, exit code 0/1
```
Cross-compiling from Linux or macOS works because the project sets `EnableWindowsTargeting`.

## iPhone app (macOS + Xcode 16)
```
brew install xcodegen
cd ios && xcodegen generate
open WorldFamilyTree.xcodeproj        # set your Team, run on the iPhone
```
**Archive from the command line (unsigned):**
```
xcodebuild -project WorldFamilyTree.xcodeproj -scheme WorldFamilyTree -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/WorldFamilyTree.xcarchive \
  CODE_SIGNING_ALLOWED=NO archive
mkdir -p build/Payload && cp -R build/WorldFamilyTree.xcarchive/Products/Applications/WorldFamilyTree.app build/Payload/
(cd build && zip -qry WorldFamilyTree-unsigned.ipa Payload)
```
**Signed export:** archive with your team and profile, then run `xcodebuild -exportArchive -exportOptionsPlist ExportOptions.plist`. CI does this automatically when the `IOS_*` secrets are set (see INSTALL.md).

## Python worker
```
pip install opencv-python-headless pytesseract pypdf numpy faster-whisper pocketsphinx
python workers/jarvis-ai/test_worker.py                 # add --require-whisper with WFT_WHISPER_MODEL=base.en
```

## CI
`.github/workflows/build.yml` defines these jobs:
- Linux .NET tests, including live Wikidata
- worker tests with faster-whisper
- Windows build, test, publish and smoke test (artifact: exe plus SHA-256)
- macOS IPA (unsigned always; signed if secrets exist)
- a GitHub release on `v*` tags
