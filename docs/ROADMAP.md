# Dev Keys Locker — Implementation Roadmap

This document tracks the planned improvements after the `v0.1.0` baseline so each milestone can be designed, implemented, tested, and shipped one by one.

---

## Current Baseline (`v0.1.0`)

- **Core & AI-Safety (`dkl_core`):** `SecretRef` (`locker://project/env/KEY`), `.env` & `.env.schema` parser/formatter, `ProjectConfig` (`devkeys.yaml`), `ProjectRegistry`, `SecretRedactor` (literal + Base64 + URL-encoded stream scrubbing), `SecretScanner`.
- **Native OS Keystores (`dkl_keystore`):** `MacOsKeychainStore` (`/usr/bin/security -i` hex stdin + `dump-keychain`), `WindowsCredManStore` (`win32` FFI `CredWrite`/`CredRead`/`CredEnumerateW`/`CredDelete`), `BiometricGate` (Touch ID / Windows Hello).
- **Localhost Bridge (`dkl_server`):** Loopback-only `shelf` server with 256-bit Bearer token, exact-port `Origin`/`Host` checks, `no-store` headers, and static Flutter Web hosting.
- **CLI & MCP (`dkl_cli`):** `init`, `set`, `get`, `delete`, `list`, `import [--shred]`, `run` (in-memory injection, `--temp-env`, `@required` pre-flight check, cross-project `locker://` resolution), `scan`, `doctor`, `ui`, `mcp` (default `allowed_mcp_commands` allowlist, `--read-only` metadata mode, `--allow-arbitrary` opt-in).
- **Web Dashboard (`dkl_web`):** Material 3 responsive dashboard with project register/unregister, environment cloning, masked/revealable secrets, drag-and-drop `.env` import, `.env.schema` preview, and leak scan.

---

## Milestone 1 — Canonical Flavors & Parity Matrix

**Goal:** Eliminate free-form comma-separated environment typos (`Dev` vs `dev`, `qa ` vs `qa`) and catch missing keys across flavors before builds or deploys fail.

- [ ] **1.1 Canonical Flavor Model (`dkl_core`)**
  - Define standard flavor presets (`local`, `dev`, `qa`, `staging`, `prod`) with default selection `dev, qa, prod`.
  - Enforce strict lowercase slug validation (`^[a-z][a-z0-9-]{0,19}$`) and normalization.
  - Attach flavor-level policies (`prod`: biometric confirmation + overwrite/delete guard; `local`: non-required personal overrides).
- [ ] **1.2 Strict CLI & Server Validation (`dkl_cli`, `dkl_server`)**
  - Reject `--env` values not declared in `devkeys.yaml` (with `"Did you mean ...?"` suggestions).
  - Add `dkl diff <flavorA> <flavorB>` CLI command to compare stored keys across flavors.
- [ ] **1.3 Flutter UI Flavor Chips & Parity Matrix (`dkl_web`)**
  - Replace the comma-separated environments text field in `New Project` and `Project Settings` with multi-select **Flavor Chips** (`local`, `dev`, `qa`, `staging`, `prod`) + validated `+ Add Custom Flavor` dialog.
  - Add a **Parity Matrix** view showing all keys across `dev | qa | prod` side by side (`Set` vs `Missing`).

---

## Milestone 2 — Zero-Browser-Exposure Secret Security

**Goal:** Ensure secret keystrokes and plaintext values are never exposed to browser DevTools, JS memory, or malicious browser extensions.

- [ ] **2.1 Native Flutter Desktop App (`apps/dkl_desktop` or shared UI package)**
  - Package the existing Flutter UI (`DashboardPage`, dialogs) as a native **macOS** and **Windows** desktop application that calls `dkl_keystore` directly in-process—eliminating the localhost HTTP bridge, URL tokens, and browser DevTools surface entirely.
- [ ] **2.2 Web UI "Blind-Drop" & Hardening (for browser `dkl ui` mode)**
  - Add strict `Content-Security-Policy` headers (`default-src 'self'; connect-src 'self'; frame-ancestors 'none'`) in `LockerServer`.
  - Add configurable idle session TTL (auto-lock after inactivity) and automatic clipboard clear (e.g., 20 seconds after copy).
  - Add an optional **Native-Prompt Mode** where clicking **Add / Reveal** in the browser triggers an OS-native secure dialog from `dkl` so secret keystrokes never enter the browser DOM or HTTP payloads.

---

## Milestone 3 — Windows `.exe` Installer & Automated Releases

**Goal:** Allow Windows and macOS developers to install and run `dkl` in seconds without installing Flutter or Dart SDKs.

- [ ] **3.1 Windows Inno Setup Installer (`packaging/windows/dev_keys_locker.iss`)**
  - Bundle `dkl.exe` + compiled `web/` into `DevKeysLocker-Setup-x64.exe`.
  - Install under `%LOCALAPPDATA%\Programs\DevKeysLocker\`, update User `PATH`, add a Start Menu shortcut (`dkl ui`), and register a clean uninstaller.
- [ ] **3.2 Release Workflow (`.github/workflows/release.yml`)**
  - Trigger on version tags (`v*.*.*`).
  - Build `DevKeysLocker-Setup-x64.exe` on `windows-latest` and `dkl-macos-arm64.tar.gz` on `macos-latest`, publishing both to GitHub Releases.
- [ ] **3.3 Live Windows Verification**
  - Verify `WindowsCredManStore` (`CredWrite`/`CredRead`/`CredEnumerateW`/`CredDelete`), `WindowsBiometricGate` (Windows Hello), and `DevKeysLocker-Setup-x64.exe` on a real Windows machine.

---

## Milestone 4 — Developer & Flutter Ecosystem Power Features

**Goal:** Deepen integration with real-time Flutter/mobile/backend workflows, backups, and performance at scale.

- [ ] **4.1 Flutter Flavor & `--dart-define` Bridge**
  - Add `dkl flutter-run --env qa -- --flavor qa` (and `dkl export-defines`) to inject flavor secrets as `--dart-define` arguments in memory without writing plaintext `env.json` files to disk.
- [ ] **4.2 Encrypted Backup & Team Handoff (`.dklvault`)**
  - Add `dkl backup` and `dkl restore` using Argon2id key derivation + AES-256-GCM authenticated encryption so `dev`/`qa` bundles can be backed up or shared safely across machines.
- [ ] **4.3 Local Access Audit Log & Rotation Warnings**
  - Log timestamp, project, flavor, key name, and caller (`cli` / `mcp` / `ui`) to `~/.dev-keys-locker/audit.log` (never logging values).
  - Surface key-age / rotation reminders in `dkl doctor` and the UI (e.g., `prod` keys older than 90 days).
- [ ] **4.4 Native macOS `Security.framework` FFI Enumeration**
  - Replace `security dump-keychain` in `MacOsKeychainStore.listSecrets` with direct `SecItemCopyMatching` FFI calls for instant listing on Macs with large keychains.
- [ ] **4.5 `--temp-env` Hardening & `.gitignore` Automation**
  - Zero-overwrite ephemeral `--temp-env` files before deletion, trap `SIGTERM` in addition to `SIGINT`, clean stale temp files on startup, and ensure `dkl init` appends `.env` / `.env.*` to `.gitignore`.
