# AlphaCloudSync Privacy Policy

- **Product:** AlphaCloudSync (Windows Desktop Utility, MIT License)
- **Publisher:** Alpha Algorithms Company (`https://github.com/AlphaAlgos/AlphaCloudSync`)
- **Effective Date:** December 31, 2026
- **Canonical Public URL:** https://alphaalgos.github.io/AlphaCloudSync/privacy.html

> **Summary:** AlphaCloudSync is a local-first, open-source Windows desktop application. Alpha Algorithms Company operates **zero backend servers** for AlphaCloudSync, collects **zero telemetry, analytics, or crash reports**, and never receives your files, Google credentials, or usage data. All cloud transfers occur directly between your Windows PC and your Google Drive account via `rclone`.

---

## 1. Scope & Data Controller
This Privacy Policy applies exclusively to **AlphaCloudSync** (`AlphaCloudSync.exe` and `AlphaCloudSync-Setup-x64.exe`), published by **Alpha Algorithms Company** under the MIT License. Because AlphaCloudSync runs entirely on your local Windows computer without any publisher-hosted backend, Alpha Algorithms Company does not collect, store, sell, rent, or have access to your personal files, credentials, folder paths, or logs.

## 2. Credentials & Authentication
- **Local Loopback Google OAuth 2.0:** Connecting a Google Drive account uses `rclone`'s local loopback OAuth flow (`http://127.0.0.1`) directly between your browser, local `rclone`, and Google's OAuth servers.
- **Local Token Storage:** OAuth access tokens, refresh tokens, and remote settings are stored strictly locally in `%APPDATA%\rclone\rclone.conf` and are never transmitted to Alpha Algorithms Company.
- **Optional Personal OAuth Credentials (Faster Mode):** User-supplied Google Cloud Desktop OAuth Client ID and Client Secret are stored strictly locally in `%APPDATA%\rclone\rclone.conf`.
- **Non-Secret Account Display Metadata:** Connected account labels, email addresses, and quota summaries are cached locally in `%LOCALAPPDATA%\AlphaCloudSync\ui-account-cache.json` and `%APPDATA%\AlphaCloudSync\account-prefs.json` for fast startup.

## 3. Cloud Data Flows
- **Google Drive Backup, Sync, Preview, Restore & Cloud-to-Cloud Transfer:** `rclone` connects directly from your Windows PC to Google Drive APIs over HTTPS/TLS, transmitting file contents and metadata (filenames, relative paths, file sizes, modification timestamps, and MD5 checksums) according to your configured folders and rules.
- **Virtual Mounted Drives:** Mounted Explorer drives (`rclone mount` + WinFsp) stream directory listings and file reads/writes directly between your PC and Google Drive over HTTPS/TLS.
- **Optional Update Checks & Binary Downloads:** Startup and manual update checks send a read-only HTTPS GET request to `https://api.github.com/repos/AlphaAlgos/AlphaCloudSync/releases/latest` (`User-Agent: AlphaCloudSync/<version>`). Approved updates and portable `rclone` downloads come directly from GitHub Releases and are verified fail-closed via SHA-256.
- **Zero Telemetry:** No analytics, tracking endpoints, advertising SDKs, or remote crash reporting exist in AlphaCloudSync.

## 4. Local Caches, Profiles & Logs
All operational files remain strictly on your Windows device:
- `%APPDATA%\rclone\rclone.conf` — Google OAuth tokens, remote configurations, and optional custom OAuth keys.
- `%APPDATA%\AlphaCloudSync\` — Settings (`settings.json`), per-account preferences (`account-prefs.json`), mount state (`mounts-state.json`), scheduled backup health (`backup-health.json`), exclusion rules, and per-account profiles (`profiles\folders-*.json`, `profiles\last-summary-*.json`, `profiles\email-archive\`).
- `%LOCALAPPDATA%\AlphaCloudSync\logs\AlphaCloudSync.log` — Local activity and troubleshooting log.
- `%LOCALAPPDATA%\AlphaCloudSync\vfs-cache\` — Temporary VFS cache for mounted drives.
- `%LOCALAPPDATA%\AlphaCloudSync\restore-backups\` — Automatic overwrite safety copies created during Restore.
- `%LOCALAPPDATA%\AlphaCloudSync\` — Extracted runtime (`runtime\`), portable `rclone` (`bin\`), non-secret UI cache (`ui-account-cache.json`), and Explorer IPC queue (`ipc-queue\`).

## 5. Data Retention & Deletion
- Local settings, profiles, caches, and logs remain on your PC only until you clear or delete them.
- Under the default **Safe Archive** policy, overwritten or deleted remote files are moved to `_CloudSync_Trash_Archive/<timestamp>` in your own Google Drive (cleanable via *Drive & Storage → Clean Old Archive (30d+)* or manually in Google Drive).
- To erase all local data permanently, unmount drives, uninstall AlphaCloudSync (or remove `AlphaCloudSync.exe`), and delete `%APPDATA%\AlphaCloudSync`, `%LOCALAPPDATA%\AlphaCloudSync`, and (if unused by other tools) `%APPDATA%\rclone`.

## 6. Account Removal & Access Revocation
- **Disconnect in App:** Use *Settings → Accounts & Connections → Sign Out / Disconnect* to remove the active remote.
- **Erase Local Profile Archive:** Signing out archives folder preferences locally in `%APPDATA%\AlphaCloudSync\profiles\email-archive\`; delete the corresponding file there to remove it permanently.
- **Revoke OAuth Access:** Revoke access directly at https://myaccount.google.com/permissions and delete the remote entry from `%APPDATA%\rclone\rclone.conf`.

## 7. Subprocessors & Third-Party Services
Alpha Algorithms Company operates **zero backend servers** and uses **zero subprocessors** to handle user data. Your PC communicates directly with:
- **Google LLC** (Google Drive API / OAuth 2.0) — governed by the [Google Privacy Policy](https://policies.google.com/privacy).
- **GitHub, Inc.** (GitHub Releases / API) — governed by the [GitHub Privacy Statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).

Local open-source engines: `rclone` and `WinFsp` (execute locally on your device).

## 8. User Controls
You have full control over selected folders, per-account JSON exclusion rules, delete policies (`Safe Archive`, `Copy-Only`, `Exact Match`), Real-Time Auto-Sync ON/OFF, Task Scheduler jobs, Global Pause, virtual drive mount/unmount and cache modes (`Online Only` vs `Offline Copy`), granular notifications, custom Google Cloud OAuth credentials, and direct manual deletion of logs, caches, and profiles.

## 9. Security
All cloud transfers use HTTPS/TLS; credentials remain strictly local; updates and binary downloads enforce fail-closed SHA-256 verification; sync includes filter-aware empty-source protection, overwrite-protected Safe Restore, mount PID identity checks, and atomic IPC queuing. Technical security controls are documented in [`SECURITY.md`](SECURITY.md). Report security or privacy vulnerabilities privately at https://github.com/AlphaAlgos/AlphaCloudSync/security/advisories/new.

## 10. Policy Changes & Contact
Updates are published at https://alphaalgos.github.io/AlphaCloudSync/privacy.html and tracked in `PRIVACY.md`. For privacy questions or support, open an issue at https://github.com/AlphaAlgos/AlphaCloudSync/issues or a private advisory at https://github.com/AlphaAlgos/AlphaCloudSync/security/advisories/new.
