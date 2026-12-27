# Delta

Delta is a browser with native platform shells: SwiftUI, AppKit, and WKWebView on macOS; WinForms and WebView2 on Windows; and GTK 3 and WebKitGTK on Linux. Browser settings, bookmarks, history, and open tabs are stored in the platform's user-data directories. Website login sessions are provided by the embedded browser engine's persistent profile.

## Build and launch

```sh
chmod +x build-app.sh
./build-app.sh
open Delta.app
```

The build script creates an Intel-only `Delta.app` in the project directory.
The bundle includes a generated Delta app icon.
Delta can open local `.html`, `.htm`, and `.xhtml` files from File → Open HTML File (⌘O), by entering a local file URL, or by opening an HTML document from Finder. Local HTML runs without JavaScript and is limited to the selected file; scripts and sibling local files are not exposed to it.
Bookmarks, history, download metadata, and session tabs are stored encrypted with AES-256-GCM in `~/Library/Application Support/Delta/browser-state.json`; browser preferences are encrypted in `preferences.enc`. The 256-bit key is held in the macOS Keychain. The directory remains private (`0700`) and files use `0600`. Existing browser state and UserDefaults preferences are migrated and removed after encrypted storage succeeds.
Web downloads use WebKit's download delegate, save to the configured downloads folder, and appear in the Downloads panel with progress; download links are handled as downloads rather than opening a blank browser tab.
Google account sign-in pages are opened in the system browser instead of an embedded login screen, because Google blocks some managed and Family Link accounts in third-party embedded WebViews. Delta cannot bypass a Google account-policy restriction.
On macOS, Google account sign-in is opened specifically in Safari. YouTube Studio uses a Safari-compatible macOS WebKit identity while remaining the real WKWebView engine; this reduces unsupported-browser detection but does not claim that YouTube Studio supports every Safari/WebKit feature or account policy.
Web pages can request file uploads through the platform's native file chooser. Delta grants a page only the file or files the user selects. YouTube Studio compatibility still depends on the platform web engine; Delta does not impersonate Chrome, and Google may reject embedded WebKit even when file selection works. If Studio continues to show its unsupported-browser warning, use a standalone browser supported by YouTube.

## Windows 10/11 x64

The Windows app is in `Platforms/Delta.CrossPlatform`. It uses .NET 8 WinForms and Microsoft Edge WebView2. WebView2 Evergreen Runtime is required; install the official Microsoft runtime if it is not already present:
<https://developer.microsoft.com/microsoft-edge/webview2/>

On Windows, install the .NET 8 SDK and WiX v4 CLI (`dotnet tool install --global wix --version 4.*`), then run:

```powershell
.\Packaging\Windows\build.ps1
```

The script publishes a self-contained `Delta.exe` in `.build/windows-publish` and creates a per-user `.msi`. Bookmarks, history, tabs, and preferences are serialized and protected with Windows DPAPI for the current user in `%APPDATA%\Delta\browser-state.json`, inheriting the per-user ACL on the AppData directory. Existing plaintext state is migrated in place. Website cookies and login state stay in `%APPDATA%\Delta\WebView2` under WebView2's profile management. Local HTML runs without JavaScript and is limited to a user-selected HTML file. The executable checks for WebView2 when starting and gives the official runtime installation link if it is missing.

## Linux

The Linux app is in `Platforms/Linux` and uses GTK 3 with WebKitGTK 4.1 (or 4.0 on older distributions). Install Python 3, PyGObject, GTK 3, and the matching WebKitGTK typelib/runtime:

```sh
# Ubuntu 24.04 / Debian releases with WebKitGTK 4.1
sudo apt install python3 python3-gi python3-cryptography libsecret-tools gir1.2-gtk-3.0 gir1.2-webkit2-4.1 libwebkit2gtk-4.1-0

# Ubuntu 22.04 / Linux Mint 21 (WebKitGTK 4.0)
sudo apt install python3 python3-gi python3-cryptography libsecret-tools gir1.2-gtk-3.0 gir1.2-webkit2-4.0 libwebkit2gtk-4.0-37

# Fedora
sudo dnf install python3 python3-gobject python3-cryptography libsecret-tools gtk3 webkit2gtk4.1
```

Run from the checkout with `python3 Platforms/Linux/delta.py`. On Debian-based systems, `bash Packaging/build-linux-packages.sh` creates a `.deb`; when installed, `rpmbuild` and `appimage-builder` are used if present to create `.rpm` and AppImage packages. The release workflow installs the pinned AppImage Builder version from `Packaging/requirements-appimage-builder.txt` in an isolated virtual environment. The AppImage depends on the system graphics stack and WebKit sandbox compatibility; test it on the target distribution before redistribution. Browser state in `~/.config/delta/browser-state.json` is encrypted with AES-256-GCM. Delta stores its key in the Secret Service via `secret-tool` when available; otherwise it uses `~/.config/delta/.state-key` with `0600` permissions inside the private `0700` directory. Website profile data and caches remain under `~/.local/share/delta` and `~/.cache/delta`. Existing plaintext state is migrated when encryption succeeds. Local HTML runs without JavaScript; arbitrary `file://` navigation from web pages is blocked.

## Cross-platform notes

The native browser engines and platform user profiles are intentionally separate; website logins work through each engine's cookies and are not synchronized between operating systems. Bookmarks, history, quick links, saved tabs, and preferences use platform-backed at-rest encryption: macOS AES-256-GCM with a Keychain key, Windows DPAPI, Linux AES-256-GCM with Secret Service or a permission-restricted fallback key, and Android AES-GCM with an Android Keystore key. Existing plaintext browser state is migrated on first launch after encrypted storage succeeds. Session state parsers validate saved URLs and bound file sizes before loading. The macOS updater verifies the release SHA-256 checksum and rejects unsafe ZIP paths and symbolic links before extraction. Release build jobs use read-only repository permissions; Android signing runs in a separate job after Gradle completes. Explicitly entered `http://` URLs remain supported for compatibility; HTTPS is the default for bare addresses, and Android WebView blocks mixed content. The offline pixel game is a local bundled HTML file and makes no network requests.

The macOS DMG can be created on macOS with `bash Packaging/build-macos-dmg.sh`. Its installer window includes a custom Delta background, an arrow between the app and Applications icons, and drag-to-install instructions. The current macOS build script produces an Intel app; Apple Silicon and Windows/Linux runtime behavior require testing on those operating systems before claiming platform certification.

## Android

The Android app is in `app/` and uses Kotlin, Jetpack Compose, Android System WebView, and AndroidX WebKit to serve the bundled offline game locally. It supports Android 6.0 (API 23) and later, including the Galaxy A32 5G and other phones, tablets, foldables, and resizable Samsung DeX windows. The layout adapts to window size and orientation; physical keyboards and touch/stylus input are handled by Android and WebView.

Open the repository root in Android Studio, or build from the command line with JDK 17 and Android SDK platform 35. Android preferences use private app storage and are excluded from Android backup. Bookmarks, quick links, history, tabs, preferences, and download identifiers are encrypted with AES-GCM using a key generated by Android Keystore; legacy plaintext preference entries are migrated and removed after a successful encrypted commit. Third-party cookies, local file/content access from WebView, and mixed content are disabled; imported HTML has JavaScript disabled and is size-limited:

```sh
./gradlew testDebugUnitTest assembleDebug bundleRelease
```

The installable debug APK is `app/build/outputs/apk/debug/app-debug.apk`. The release App Bundle is `app/build/outputs/bundle/release/app-release.aab`. GitHub Releases publish the debug APK for testing and an unsigned AAB unless signing secrets are configured. To sign a local release for Google Play, set `DELTA_RELEASE_STORE_FILE`, `DELTA_RELEASE_STORE_PASSWORD`, `DELTA_RELEASE_KEY_ALIAS`, and `DELTA_RELEASE_KEY_PASSWORD` in the build environment before running `./gradlew bundleRelease`; never commit the signing key or credentials. For signed Android release assets in GitHub Actions, configure `ANDROID_SIGNING_KEY_BASE64` (base64-encoded upload keystore), `ANDROID_SIGNING_STORE_PASSWORD`, `ANDROID_SIGNING_KEY_ALIAS`, and `ANDROID_SIGNING_KEY_PASSWORD` repository secrets. Play Console requires a signed upload bundle.

Android stores encrypted browser preferences, bookmarks, quick links, history, open tabs, and download identifiers in the app's private data directory. Bookmarks and start-page quick links are separate lists. WebView cookies and login sessions stay in its Android app profile. Downloaded files are stored in Delta's app-specific Downloads folder and can be opened from the browser's Downloads list. The HTML file picker asks for access only when a file is selected. No Delta account or cloud sync is used.

Google search supports an optional AI Mode toggle in Settings. When enabled, text searches open Google's Gemini AI app with the query. Android checks the latest GitHub release and shows an **Обновить** button in the browser toolbar when a newer Delta version is available.

## Safe Browsing

Delta Safe Browsing is enabled by default. Android uses Android System WebView's built-in Safe Browsing service. macOS, Windows, and Linux can query Google Safe Browsing Lookup API v4; configure `DELTA_SAFE_BROWSING_API_KEY` in the environment, or enter a key in browser settings. Without a key, or if the check times out or cannot reach Google, navigation is allowed. A detected threat is blocked by a warning page with an explicit unsafe override. Google receives URLs checked by the API, and Android WebView may transmit URLs to its Safe Browsing provider. You can turn the feature off in settings.

See [PRIVACY.md](PRIVACY.md) for local data and network behavior, and [SECURITY.md](SECURITY.md) for encryption details and vulnerability reporting.

On macOS, the release DMG contains `Delta.app` and an `Applications` shortcut; drag Delta onto Applications to install it. The ZIP remains available for users who prefer to unpack the app manually.

## Downloading and publishing releases

Download the latest builds from the repository's [Releases](https://github.com/danielkrvideo-stack/Delta/releases) page. macOS releases include an Intel ZIP and a drag-to-Applications DMG. Windows releases include an x64 MSI installer and a portable ZIP. Linux releases include DEB, RPM, and AppImage packages. Android releases include a debug APK for device testing and an unsigned AAB for signing before Google Play upload. Windows requires the Microsoft Edge WebView2 Evergreen Runtime; the application links to Microsoft's installer if the runtime is missing. Debian/RPM packages use the distribution's GTK and WebKitGTK dependencies; AppImage still requires a compatible Linux graphics stack.

To publish a new release, push the source to `danielkrvideo-stack/Delta`, then push a version tag:

```sh
git tag v0.1.7
git push origin v0.1.7
```

GitHub Actions builds the Intel macOS archive, Windows MSI and portable ZIP, and Linux DEB, RPM, and AppImage, then attaches them to the tagged GitHub release with SHA-256 checksums. Delta checks the latest public GitHub release and offers updates from the browser toolbar on macOS. Installers must be stored in a folder the current macOS user can modify; `/Applications` may require administrator permissions.
