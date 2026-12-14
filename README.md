# Luma — Personal Finance for iOS 26+

Luma is a minimal, Liquid Glass iOS 26+ personal finance app for PKR (`Rs`) with instant natural-language, voice, and receipt transaction logging.

## What's Inside

- **iOS 26 Native SwiftUI + Liquid Glass**: Built with `glassEffect`, `GlassEffectContainer`, SwiftData local persistence, SF Pro optical typography, tabular numerals, Reduce Motion support, and Light + Dark modes.
- **Voice-to-Text (`AssemblyAI`)**: Tap the mic in the floating bottom composer to dictate in English or Roman Urdu (`universal-2` with auto language detection).
- **AI Transaction Parsing (`Nebius Token Factory` — `zai-org/GLM-5.3-Flash`, `reasoning_effort: "high"`)**: Understands multi-item utterances, Pakistani shorthand (`1.85k`, `2 lakh`, `hazaar`), relative dates, accounts, transfers, categories, and brand detection.
- **Receipt & Screenshot OCR**: Tap `+` in the composer → **Scan Receipt or Screenshot** to run on-device Vision OCR and log straight through GLM 5.3 Flash.
- **On-Device Cached Brand & Bank Logos**: Waterfall lookup — **On-device Cache → Firecrawl (`/v2/scrape` branding) → Exa (`/search`) → Apple App Store & official domain icons (zero-key) → Context.dev (`/v1/brand/retrieve`, strictly last resort)**. Every fetched logo is automatically analyzed for circular framing (`white`, `black`, or `cover`) and persisted on-device.

---

## How API Keys Work (No Accounts Needed!)

Since Luma is a personal app you sideload onto your iPhone, **no user accounts or backend server are required**. You have two options for adding your API keys (and you can mix them):

### Option A — In-App on Your iPhone (Recommended, Easiest)
1. Open Luma on your iPhone.
2. Tap the **Wallet** button (top-right) → tap the **Gear** icon (top-right of Accounts) to open **API Keys & Settings**.
3. Paste your keys individually, **or** tap **Paste Keys JSON from Clipboard** with a single snippet:
   ```json
   {
     "nebius": "YOUR_NEBIUS_KEY",
     "assemblyai": "YOUR_ASSEMBLYAI_KEY",
     "firecrawl": "OPTIONAL_FIRECRAWL_KEY",
     "exa": "OPTIONAL_EXA_KEY",
     "contextdev": "OPTIONAL_CONTEXTDEV_KEY"
   }
   ```
4. Keys are stored securely in your iPhone's **iOS Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and survive weekly Sideloadly refreshes automatically.

> Note: Only **Nebius** (LLM) and **AssemblyAI** (Voice) are required for AI logging. Logo discovery already works out of the box with zero logo keys via App Store & domain icons, and gets even better if you add Firecrawl or Exa!

### Option B — Bake Keys Into the IPA at Build Time
- **Local Xcode build**: Copy `Config/Secrets.xcconfig.template` to `Config/Secrets.xcconfig` (gitignored) and fill in your keys.
- **GitHub Actions build**: Add `LUMA_NEBIUS_API_KEY`, `LUMA_ASSEMBLYAI_API_KEY`, etc. under **Repository Settings → Secrets and variables → Actions**.

---

## Building & Sideloading with Sideloadly (From Windows)

Because iOS apps must be compiled with Xcode 26 on macOS, this repo includes an automated GitHub Actions CI/CD workflow (`.github/workflows/build-ipa.yml`) that builds, tests, and publishes a **GitHub Release** with `Luma.ipa` attached:

1. Push this folder to a **private** GitHub repository (`main` or `master`).
2. Wait for the **Build & Release Luma IPA** action to finish (or trigger it anytime from **Actions → Build & Release Luma IPA → Run workflow**).
3. Open the **Releases** tab on your GitHub repository and download **`Luma.ipa`** directly (no unzipping needed).
4. Open **Sideloadly** on Windows, connect your iPhone, drag `Luma.ipa` into Sideloadly, enter your Apple ID, and click **Start**.
5. On your iPhone: **Settings → General → VPN & Device Management** → trust your developer certificate, then open **Luma**!

*(If you have a Mac with Xcode 26, just open `Luma.xcodeproj`, select your iPhone, and hit Run — or run `xcodegen generate` after editing `project.yml`.)*
