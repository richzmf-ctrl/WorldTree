# Installing WorldFamilyTree DNA 0.1.0

## 1. Get the build

Open GitHub Actions in this repository and select the **"WorldFamilyTree DNA (iOS)"** workflow. Then open the latest successful run on your branch and download the artifact **`WorldFamilyTreeDNA-V0.1.0-unsigned-ipa`**. It contains:

- `WorldFamilyTreeDNA-V0.1.0.ipa`
- `SIGNING-REQUIRED.txt`
- `SHA256.txt`, which you can use to check the download.

> ⚠️ **The CI IPA is unsigned.** It was built with code signing disabled because no Apple signing certificate is configured in this repository. iOS will **not** install an unsigned IPA. You must sign it first using one of the options below.

## 2. Install on your iPhone

### Option A: build from source with Xcode (simplest with a free Apple ID)

1. Use a Mac with Xcode 16 or later (Xcode 26 enables the optional on-device Foundation Models features) and run `brew install xcodegen`.
2. Run `cd WorldFamilyTreeDNA && xcodegen generate && open WorldFamilyTreeDNA.xcodeproj`.
3. Select the *WorldFamilyTreeDNA* target, then *Signing & Capabilities*. Choose your team.
   - If you have no paid developer account, change the bundle id to something unique, for example `com.yourname.worldfamilytreedna`.
4. Connect your iPhone, enable Developer Mode on it (Settings → Privacy & Security), choose it as the run destination, and press Run.
   - Apps signed with a free Apple ID expire after 7 days.

### Option B: re-sign the CI IPA

Use any IPA signing tool that signs with your own Apple ID or certificate. The provisioning profile must match the bundle id `com.zmftechnologies.worldfamilytreedna`, or a bundle id you changed it to.

### Option C: let CI produce a signed IPA

Add these repository secrets: `IOS_CERT_P12_BASE64`, `IOS_CERT_PASSWORD`, `IOS_PROVISION_PROFILE_BASE64` and `IOS_TEAM_ID`. You can also add `IOS_EXPORT_METHOD`, which defaults to `development`.

When the secrets are present, the workflow archives with manual signing, exports with `ExportOptions.plist`, and uploads a second artifact, `WorldFamilyTreeDNA-V0.1.0-signed-ipa`. Never commit certificates or profiles to the repository; the validation job rejects them.

## 3. First launch

- Choose **Create my tree**, **Import a GEDCOM file**, or **Explore demonstration data** (fictional people, labelled DEMO).
- Online research is **off** until you enable it in Settings. Raw DNA never leaves the device.
- To use NARA catalog search, add your own NARA API key in Settings. It is stored in the Keychain.
- FamilySearch requires an approved FamilySearch developer integration. It is listed but not active in this build.

## Requirements

- iOS 17 or later. The app is designed for iPhone 16 Pro and also runs on other iPhones and on iPad.
- Voice input requires on-device speech recognition support for your language.
- The J.A.R.V.I.S. rephrasing model requires iOS 26 on an Apple Intelligence–capable device. Everything else works without it.
