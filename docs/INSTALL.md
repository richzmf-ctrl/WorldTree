# Installing WorldFamilyTree

## 1. Windows headquarters (Windows 10/11 x64)
1. Download `WorldFamilyTree.exe` from the CI artifact `WorldFamilyTree-win-x64` (or from a GitHub release). Check it against `SHA256.txt`.
2. Run it. No installer and no .NET runtime are needed because the exe is self-contained. Windows SmartScreen may warn you, because the exe is not code-signed. Choose *More info → Run anyway*.
3. Data is stored in `%LOCALAPPDATA%\WorldFamilyTree`. Set the environment variable `WORLDTREE_DATA` to use a different folder.
4. When Windows Firewall asks, allow **Private networks only**. Never allow public networks.
5. Go to **My Family Tree** and import a GEDCOM file, then choose *Set as me* on yourself. That person becomes your perspective and the FameLines root.
6. Optional: under **Settings**, turn on *Start with Windows* (it starts in the tray), *Keep the PC awake while research is pending*, and a research schedule.

### Optional local AI (free, no paid APIs)
| Feature | Install |
|---|---|
| Media worker | Python 3.10+ (`winget install Python.Python.3.12`), then **Settings → Install worker Python packages** |
| OCR | `winget install UB-Mannheim.TesseractOCR` |
| Audio and video | `winget install Gyan.FFmpeg` |
| Local language model for JARVIS wording | `winget install Ollama.Ollama`, then `ollama pull qwen2.5:3b` (ECO/BALANCED) or a 7B model (RESEARCH MAX) |

On a GT 1030 (about 2 GB of VRAM), models run mostly on the CPU. Use **Settings → Run benchmark** to see real speeds.

### Running in the background
Closing the window keeps headquarters running in the tray. Research continues while the PC is on and awake. `WorldFamilyTree.exe --background` starts straight to the tray, and `--headless` runs with no UI.

## 2. iPhone app
Apple does not allow installing an app that is not signed. CI produces:
- `WorldFamilyTree-0.2.0-unsigned.ipa` on every build. It is a genuine Payload/ archive and must be signed before it can be installed.
- `WorldFamilyTree-0.2.0-signed.ipa` only when signing secrets are configured (see below).

**Fixed download link:** every push replaces the `ios-latest` pre-release, so the newest build is always at
<https://github.com/richzmf-ctrl/WorldTree/releases/download/ios-latest/WorldFamilyTree-unsigned.ipa>
(release page: <https://github.com/richzmf-ctrl/WorldTree/releases/tag/ios-latest>).

The **THRULINES** tab works straight away without pairing. Tap the import button, pick your `.ged` file in Files, and your lines appear. Pairing with headquarters (below) unlocks the other tabs.

Ways to get it onto your iPhone 16 Pro:
- **Xcode (free Apple ID).** On a Mac, run `brew install xcodegen && cd ios && xcodegen generate`, then open `WorldFamilyTree.xcodeproj`. Pick your team under *Signing & Capabilities*, plug in the iPhone and press Run. Apps signed with a free account expire after 7 days.
- **Sign the unsigned IPA** with your own Apple ID using a sideloading tool such as AltStore or Sideloadly.
- **CI-signed IPA.** Add these repository secrets: `IOS_CERT_P12_BASE64` (base64 of your development .p12), `IOS_CERT_PASSWORD`, `IOS_PROVISION_PROFILE_BASE64` (a development or ad-hoc profile that includes your iPhone's UDID, for bundle id `com.zmftechnologies.worldfamilytree`) and `IOS_TEAM_ID`. The next build then attaches a signed IPA that you can install with Apple Configurator or Finder.

### Pairing
1. On the PC, open **Mobile Devices**. Note the address and the certificate fingerprint, then press **Generate pairing code**.
2. On the iPhone, enter the address, tap Connect, and check that the fingerprint matches the one on the PC. Then enter the 8-digit code. The code works once and expires after 5 minutes.
3. Allow *Local Network* access when iOS asks.

### Away from home: use a private VPN
**Never** port-forward port 5780 on your router. Instead, install **Tailscale** (or WireGuard) on both the PC and the iPhone, then pair using the PC's Tailscale address (100.x.y.z). The traffic stays end-to-end encrypted inside your private network, and the app's certificate pinning still applies.
