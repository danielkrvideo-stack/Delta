# Delta Privacy Policy

**Effective date: December 2, 2026**

Delta is a local-first browser. It has no Delta account, cloud synchronization, advertising, analytics SDK, or Delta-operated telemetry service. Delta does not upload browsing history, bookmarks, saved tabs, quick links, preferences, or downloaded files to Delta-operated servers.

This policy describes the current code in this repository. Platform stores and operating-system vendors may separately collect information under their own policies.

## Data stored on your device

| Platform | Browser state and protection | Other local browser data |
|---|---|---|
| macOS 13+ (Intel build) | Bookmarks, history, download metadata, and saved tabs are AES-256-GCM encrypted in `~/Library/Application Support/Delta/browser-state.json`. Preferences, including the home page, search engine, appearance, download folder, and offline-game record, are encrypted in `~/Library/Application Support/Delta/preferences.enc`. The 256-bit encryption key is stored in the macOS Keychain. The application migrates legacy state and UserDefaults preferences, removing the plaintext entries after encrypted storage succeeds. | WebKit manages site cookies, login sessions, website data, and caches in the current macOS user profile. Downloaded files are saved in the selected folder and are not encrypted by Delta. |
| Windows 10/11 x64 | Bookmarks, history, saved tabs, and preferences are protected with Windows DPAPI using `DataProtectionScope.CurrentUser` in `%APPDATA%\Delta\browser-state.json`. Existing plaintext state is replaced with the protected format after it is read successfully. | WebView2 manages its website profile under `%APPDATA%\Delta\WebView2`. Downloaded files are saved in the chosen folder and are not encrypted by Delta. |
| Linux x86_64 | Bookmarks, history, saved tabs, and preferences are AES-256-GCM encrypted in `$XDG_CONFIG_HOME/delta/browser-state.json` (normally `~/.config/delta/browser-state.json`). Delta stores the key in the user's Secret Service using `secret-tool` when available. If no usable Secret Service is available, the key is kept in `~/.config/delta/.state-key` with mode `0600`; the containing Delta configuration directory is mode `0700`. Existing plaintext state is replaced only after migration succeeds. | WebKitGTK site data and cache are managed under `$XDG_DATA_HOME/delta` and `$XDG_CACHE_HOME/delta` (normally `~/.local/share/delta` and `~/.cache/delta`). Downloaded files are not encrypted by Delta. |
| Android 6.0+ | Bookmarks, quick links, history, saved tabs, preferences, and download identifiers are AES-GCM encrypted in Delta's private SharedPreferences. The AES key is generated and held by Android Keystore. Android backup is disabled for the application. Legacy plaintext preference entries are removed after the encrypted migration commits successfully. | Android System WebView manages its site profile in the app's private storage. Downloaded files are saved in Delta's app-specific Downloads folder and are not encrypted by Delta. |

If existing encrypted data cannot be decrypted because its key is unavailable or the file is damaged, Delta logs the problem and avoids overwriting that encrypted data. The browser may open with default state while persistence is unavailable. Reinstalling, resetting, or removing the platform key can make encrypted browser state unrecoverable; operating-system backups or device migration may not include these keys.

At-rest encryption protects the listed state files against casual or cross-user file access. It does not protect data from malware or processes running as the same user, a compromised operating system, or someone using an already unlocked device. Website profiles, cookies, caches, downloaded files, and data held in browser process memory are managed separately and are not claimed to be encrypted by Delta's state-file encryption.

## Network connections

Delta has no Delta-operated backend for accounts, sync, analytics, telemetry, or collecting browser state. When you visit a site, the relevant site and its embedded resources receive ordinary connection data such as your IP address, requested URLs, cookies, and information provided by your browser engine. Sites' own privacy policies apply. Delta supports explicitly entered HTTP URLs; HTTP does not encrypt traffic. HTTPS is used by default for bare addresses.

Additional connections in the current implementation:

- **Safe Browsing:** Android uses Android System WebView's built-in Google Safe Browsing integration when enabled. On macOS, Windows, and Linux, Delta sends each top-level HTTP/HTTPS URL to Google's Safe Browsing Lookup API v4 when the feature is enabled and an API key is configured in the environment (`DELTA_SAFE_BROWSING_API_KEY`) or browser settings. Google receives those checked URLs and normal request metadata. Results are cached in memory for 20 minutes. If no key is configured, the request fails, or the 1.5-second timeout is exceeded, Delta allows navigation. The feature can be disabled in settings. No Delta-hosted service receives these URLs.
- **macOS update checks:** Delta checks the public GitHub Releases API when a browser window opens and when an update check is requested. GitHub receives the request's network metadata and Delta's macOS user-agent; no browsing history or local state is sent. If an update is downloaded, the release asset and checksum are fetched from GitHub over HTTPS.
- **macOS connectivity diagnosis:** After certain network loading failures, Delta may request small connectivity-test resources from Apple and Cloudflare to distinguish a device-wide connection failure from a site-specific problem. These requests disclose normal network metadata to those providers and do not include browser history or saved state.
- **Website content:** All platforms may connect to the sites and resources you navigate to, including redirects, favicons, downloads, and content requested by those sites, through the platform's native web engine. If you choose files in a website's upload dialog, those selected files are sent to that website under its own service and privacy terms; Delta does not independently upload them.
- **Google account sign-in:** On Google Accounts pages that require a supported browser, Delta opens the URL in the operating-system browser instead of keeping authentication in an embedded WebView. Google receives the sign-in data and applies its account and Family Link policies directly. Delta does not collect Google account credentials or receive them unless the account flow is implemented with an explicit platform authorization provider.
- **Offline game:** The bundled offline game makes no network requests.

Windows, Linux, and Android builds do not currently implement a Delta release-update checker. No browser-state synchronization occurs between platforms.

## Retention and controls

Browser state remains on the device until you remove it using Delta's available history/site-data controls or delete the application's local data. Downloaded files remain in their download location until you remove them. Clearing site data in a platform web engine may remove cookies and login sessions.

To ask a question or report a privacy concern, use the repository maintainer's GitHub contact channel: <https://github.com/danielkrvideo-stack/Delta>.
