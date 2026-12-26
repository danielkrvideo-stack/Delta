# Delta Security Policy

## Supported platforms and versions

The current repository targets these platform versions and architectures:

| Platform | Target |
|---|---|
| macOS | macOS 13 or later; the release build is Intel x86_64. CI builds on macOS 15 Intel. |
| Windows | Windows 10/11 x64, .NET 8, and Microsoft Edge WebView2 Evergreen Runtime. |
| Linux | x86_64, Python 3.10 or later, GTK 3, and WebKitGTK 4.0 or 4.1. CI smoke-tests Ubuntu 22.04 and 24.04. |
| Android | Android 6.0 (API 23) or later; current build target is API 35. |

Security fixes are developed against the current `main` branch and the latest published release. Older releases may not receive fixes; update to the latest release where possible. Platform packaging and runtime behavior should be validated on the specific supported operating system.

## Security architecture

- **Encrypted browser state:** macOS stores a generated 256-bit key in Keychain and uses CryptoKit AES-256-GCM for state and preferences. Windows protects the browser-state file with DPAPI for the current Windows user. Linux encrypts browser state with AES-256-GCM and uses the Secret Service through `secret-tool` where available; if no usable keyring exists, it uses a key file with `0600` permissions inside a `0700` configuration directory. Android uses AES-256-GCM with a non-exportable key held by Android Keystore.
- **Migration and failure behavior:** Existing plaintext browser-state/preferences are migrated to encrypted storage at startup. Legacy plaintext entries are removed only after encrypted persistence succeeds. If an encrypted file cannot be authenticated or its key is unavailable, the application logs the error and avoids replacing the existing encrypted data with defaults. OS keyrings and Android Keystore are not a defense against malware or processes already running with the same user's access; Android keys may be hardware-backed depending on the device.
- **Web content isolation:** Delta uses WKWebView, WebView2, WebKitGTK, and Android System WebView rather than implementing a browser engine. User-selected local HTML is restricted to the selected document and runs without JavaScript. Platform-specific navigation checks and WebView settings limit local-file access; Android additionally disables WebView file/content access and mixed content. Website file uploads use a native picker and are limited to files explicitly selected by the user. On macOS, the blob-download bridge is registered in an isolated WebKit content world, handles only trusted main-frame clicks, and rejects payloads larger than 100 MiB before decoding. The bundled offline game is trusted application content and is separate from imported local documents. Continue to treat downloaded files and user-selected documents as untrusted.
- **Google account authentication:** Google Accounts and managed-account sign-in are delegated to the operating-system browser on macOS, Windows, Linux, and Android instead of being performed in an embedded third-party WebView. Delta does not spoof browser identity or bypass Google, OAuth, or Family Link restrictions.
- **Safe Browsing:** When enabled, macOS, Windows, and Linux use Google's Safe Browsing Lookup API v4 if an API key is configured; Android uses the native Android System WebView Safe Browsing integration. Detected threats are blocked by a warning interstitial with an explicit user override. API lookups have a short timeout and fail open when unavailable. The API-based checks disclose checked URLs to Google; users can disable the feature in settings. The Android WebView provider may also transmit URLs to its Safe Browsing service.
- **Updates and releases:** The macOS update checker requires trusted HTTPS GitHub release endpoints, verifies the published SHA-256 checksum, and validates archive entries before extraction. Release workflows publish SHA-256 checksums for release assets. Automated release builds use narrowly scoped GitHub Actions permissions, and Android signing is separated from the untrusted build job.
- **Transport:** HTTPS is used by default for bare addresses, but explicitly entered HTTP URLs remain supported. HTTP traffic is not encrypted. Browser-engine cookies, website profiles, downloaded files, and data in process memory are not covered by Delta's browser-state file encryption.

At-rest encryption is intended to protect browser state files from casual or cross-user access. It does not protect against a compromised operating system, same-user malware, a person using an unlocked session, or loss of the platform encryption key. Linux's fallback key file is protected by Unix file permissions but is stored on the same user account and filesystem as the encrypted state.

## Reporting a vulnerability

Please report security issues privately using GitHub's **Report a vulnerability** option for the Delta repository, if available:

<https://github.com/danielkrvideo-stack/Delta/security/advisories/new>

If private reporting is unavailable, contact the repository maintainer through GitHub: <https://github.com/danielkrvideo-stack/Delta>. Do not publish exploit details or sensitive user data in a public issue.

Include the affected platform and Delta version, a concise impact description, reproducible steps, and any relevant logs with secrets and personal data removed. Please allow the maintainer a reasonable opportunity to investigate and prepare a fix before public disclosure. Delta does not currently promise a bounty or a fixed response time.
