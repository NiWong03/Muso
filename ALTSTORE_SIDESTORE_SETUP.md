# Installing & Updating Muso: Xcode, AltStore Classic & SideStore

Muso supports **three** ways to install on your iPhone so you can pick whatever fits your workflow best:

1. **Method 1 — Direct Xcode Deployment** (always works on macOS, ideal for development & debugging)
2. **Method 2 — AltStore Classic + Custom Source** (install & auto-refresh over Wi-Fi from a Mac or Windows PC)
3. **Method 3 — SideStore + Custom Source** (install & auto-refresh **directly on your iPhone without a computer** after one-time setup)

---

## Custom Source URL

Once you merge into `main` (or use your active branch URL), your AltStore Classic / SideStore Custom Source URL is:

- **`main` branch (recommended):**
  `https://raw.githubusercontent.com/EthanHom/Muso/main/altstore-source.json`
- **Current branch (`6-feature/siri-carplay-artists-likes-auto-altstore`):**
  `https://raw.githubusercontent.com/EthanHom/Muso/6-feature/siri-carplay-artists-likes-auto-altstore/altstore-source.json`

> **Important:** Before installing from the Custom Source for the first time, publish at least one `Muso.ipa` release (see **Publishing Releases & OTA Updates** below) so the `downloadURL` in `altstore-source.json` points to a real GitHub Release `.ipa` file!

---

## Method 1: Direct Xcode Deployment (Kept Fully Intact)

Nothing in `MusoStarter.xcodeproj` was altered for sideloading — standard Xcode builds work identically:

1. Clone or download this repository on your Mac and open `MusoStarter.xcodeproj` in **Xcode 26.2+**.
2. Select the **MusoStarter** target → **Signing & Capabilities**:
   - Check **Automatically manage signing**.
   - Select your Apple Developer **Team** (free Personal Team or paid Apple Developer account).
   - If needed, change **Bundle Identifier** to a unique value (e.g., `com.yourname.Muso`).
3. *(Optional)* To enable Google Sign-In & YouTube Sync, follow [GOOGLE_SETUP.md](GOOGLE_SETUP.md) to create `Config/Google.local.xcconfig`.
4. Connect your iPhone via USB (or wireless debugging), choose your device in the Xcode toolbar, and press **⌘R (Run)**.

---

## Method 2: AltStore Classic + Custom Source

Best if you have a Mac or Windows PC on the same Wi-Fi network.

### One-Time Setup
1. Install **AltServer** on your Mac or Windows PC from [altstore.io](https://altstore.io/).
2. Connect your iPhone via USB, launch AltServer, and click **Install AltStore → [Your iPhone]**.
3. On your iPhone, go to **Settings → General → VPN & Device Management** and **Trust** your Apple ID certificate.
4. Enable **Developer Mode** under **Settings → Privacy & Security → Developer Mode** (if prompted).

### Adding the Muso Custom Source & Installing
1. Open **AltStore** on your iPhone.
2. Tap the **Browse** tab → tap **Sources** (top right) → tap **`+`**.
3. Paste the **Muso Custom Source URL**:
   ```
   https://raw.githubusercontent.com/EthanHom/Muso/main/altstore-source.json
   ```
4. Tap **Add Source**.
5. Find **Muso** under Browse → tap **Free / Install** (AltStore automatically signs the unsigned `Muso.ipa` with your Apple ID!).
6. Keep AltServer running on your Mac/PC — AltStore refreshes Muso automatically over Wi-Fi every 7 days and notifies you whenever you publish a new version to `altstore-source.json`.

---

## Method 3: SideStore + Custom Source (PC-Free Refresh)

Best if you want **on-device 7-day refreshes and OTA updates without needing a computer nearby**.

### One-Time Setup
1. Follow the official SideStore install guide at [sidestore.io](https://sidestore.io/) to install **SideStore** onto your iPhone once using AltServer and generate your pairing file (`JitterbugPair` / `idevice_pair`).
2. Install **StosVPN** (or **WireGuard** with the SideStore loopback profile) on your iPhone as directed by SideStore so refreshes work on-device over Wi-Fi.
3. Open **SideStore**, sign in with your Apple ID, and refresh SideStore once to confirm the VPN loopback works.

### Adding the Muso Custom Source & Installing
1. Open **SideStore** on your iPhone.
2. Go to **Sources** → tap **`+`**.
3. Paste the **Muso Custom Source URL**:
   ```
   https://raw.githubusercontent.com/EthanHom/Muso/main/altstore-source.json
   ```
4. Tap **Add Source**.
5. Open the **Muso** source and tap **Install** (SideStore signs `Muso.ipa` directly on your iPhone!).
6. Whenever you're on Wi-Fi with StosVPN/WireGuard toggled on, open SideStore → **My Apps → Refresh All** (or install newly published Muso updates in one tap!).

---

## Publishing Releases & OTA Updates

You have two ways to build `Muso.ipa` and update `altstore-source.json`:

### Option A: Automated GitHub Actions (Recommended)
This repo includes [`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml):
- **Via Git Tag:**
  ```sh
  git tag v1.0.0
  git push origin v1.0.0
  ```
- **Or Manually in GitHub:** Open your repo on GitHub → **Actions** → **Build & Publish AltStore / SideStore IPA** → **Run workflow** → enter a version (e.g., `1.0.0`) and release notes.

GitHub Actions automatically builds an unsigned `Muso.ipa`, creates the GitHub Release, computes the exact file size, and commits the updated `altstore-source.json` — AltStore Classic & SideStore will show the update automatically!

### Option B: Build `Muso.ipa` Locally on Your Mac
If your Mac has Xcode 26.2 installed (recommended whenever GitHub's hosted macOS runner doesn't yet have the newest Xcode beta/SDK):
```sh
# 1. Build unsigned build/Muso.ipa locally (leaves Xcode signing untouched)
sh scripts/build_unsigned_ipa.sh

# 2. Upload build/Muso.ipa to a GitHub Release (e.g. tag v1.0.0)
gh release create v1.0.0 build/Muso.ipa --title "Muso v1.0.0" --notes "Muso release"

# 3. Update altstore-source.json with exact version, size, and download URL
python3 scripts/update_altstore_source.py \
  --version 1.0.0 \
  --build-version 1 \
  --ipa build/Muso.ipa \
  --download-url "https://github.com/EthanHom/Muso/releases/download/v1.0.0/Muso.ipa" \
  --notes "Initial release"

# 4. Commit and push altstore-source.json
git add altstore-source.json
git commit -m "Update altstore-source.json for v1.0.0"
git push
```

---

## Sideloading Notes & Limitations
- **Free Apple ID Limits:** Apple limits free Apple IDs to **3 active sideloaded apps** (including AltStore/SideStore itself) and **10 App IDs per 7 days**, with a **7-day expiration** (automatically renewed by AltStore/SideStore refresh).
- **Paid Apple Developer Account (\$99/yr):** Extends signing to **365 days**, removes the 3-app limit, and unlocks optional Apple entitlements like **CarPlay Audio**.
- **Google Sign-In:** If you want Google Sign-In inside an `.ipa` built for personal use, configure `Config/Google.local.xcconfig` locally before running `sh scripts/build_unsigned_ipa.sh` (never commit `Config/Google.local.xcconfig`).
- **Siri Voice Control:** Muso's Siri App Shortcuts (`"Hey Siri, play playlist [name] in Muso"`) require **zero special entitlements** and work on free Apple IDs!
