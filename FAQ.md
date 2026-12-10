# Frequently Asked Questions (FAQ)

A developer guide explaining how **Dev Keys Locker (`dkl`)** stores, protects, and injects secrets across local projects, AI coding assistants, Flutter apps, and CI/CLI tools.

---

## Table of Contents
1. [Core Security & AI Safety](#1-core-security--ai-safety)
2. [Working with `.env` and `.env.schema`](#2-working-with-env-and-envschema)
3. [Inspecting & Managing Keychain Values](#3-inspecting--managing-keychain-values)
4. [Consuming Secrets in Projects & Flutter Apps](#4-consuming-secrets-in-projects--flutter-apps)
5. [MCP Server (`dkl mcp`) Security](#5-mcp-server-dkl-mcp-security)
6. [Web UI Security, Flavors & Windows Packaging](#6-web-ui-security-flavors--windows-packaging)

---

## 1. Core Security & AI Safety

### Why not write secrets from the OS Keychain back into a `.env` file before running a project?
If plaintext values are written back into `.env` on disk, AI coding assistants (Antigravity, Cursor, Claude Code, Copilot, Windsurf) can still read `.env` directly as workspace context—exposing real API keys and database credentials to LLM context windows and logs.

Instead, Dev Keys Locker keeps real values exclusively inside **macOS Keychain** or **Windows Credential Manager**, keeps only an AI-safe **`.env.schema`** on disk, and injects secrets **directly into child-process memory** when you run your app with `dkl run`.

### Can I store my own GitHub token or CLI credentials inside `dkl` itself?
Yes. Any CLI tool that reads credentials from environment variables works out of the box:

```bash
# Store token securely via hidden prompt (never touches shell history or disk)
dkl set --project dev-git --env prod GITHUB_TOKEN

# Run your CLI tool with the token injected in memory only
dkl run --project dev-git --env prod -- <command>
```

---

## 2. Working with `.env` and `.env.schema`

### How does `dkl` work with existing `.env` files, and what is `.env.schema`?
- **Migrating an existing `.env`:**
  Run `dkl import .env --shred` (or use **Import `.env`** in the Web UI). `dkl` parses every `KEY=VALUE`, stores the real values in your OS Keychain, writes `.env.schema` + `.env.example`, and deletes (`--shred`) the plaintext `.env` file.
- **What `.env.schema` is:**
  An AI-safe, Git-committable contract file that contains **zero real secret values**—only key names, metadata annotations (`@required`, `@optional`, `@sensitive`, `@public`, `@type=...`), descriptions, non-secret defaults, and OS Keychain reference URIs (`locker://<project>/<env>/<KEY>`).

### What happens if neither `.env` nor `.env.schema` exists in a project directory?
`dkl` still works without either file:
- **Fallback context:** If `devkeys.yaml` is also absent, `dkl` defaults `project` to the **current folder name** and `environment` to **`dev`** (overridable with `--project` / `--env`).
- **Storing keys:** `dkl set KEY` and `dkl ui` save directly into your OS Keychain—and both automatically sync the key name (never the secret value) into `.env.schema` when inside an initialized project.
- **Running commands:** `dkl run -- <cmd>` fetches whatever keys exist in your OS Keychain for `(project, env)` and injects them into memory. Without `.env.schema`, `@required` pre-flight validation and `@public` defaults are simply skipped.
- **Recommended setup:** Run `dkl init` once inside a project to scaffold `devkeys.yaml`, `.env.schema`, `.aiignore`, `.cursor/rules/secrets.mdc`, and `AGENTS.md`.

---

## 3. Inspecting & Managing Keychain Values

### How do I see which projects, keys, and values exist in the OS Keychain?
You can inspect stored secrets in three ways:

1. **Flutter Web Dashboard (`dkl ui`):**
   - Automatically discovers projects from both `~/.dev-keys-locker/registry.json` and your OS Keychain.
   - Displays `In Keychain` vs `Missing (Required)` status badges.
   - Masks values (`••••••••••••••••••••`) by default; click the **Reveal (eye)** button to view a single value (auto-hides after 15 seconds) or **Copy**.
2. **CLI Commands:**
   ```bash
   # Check vault health and total stored secret count
   dkl doctor

   # List key names for a project/environment (never prints values)
   dkl list --project my-app --env dev

   # List all projects and keys across your entire workspace/Keychain
   dkl list --all
   dkl projects

   # Print a single secret value
   dkl get --project my-app --env dev API_KEY
   ```
3. **Native OS Tools:**
   - **macOS (`Keychain Access.app`):** Search for `dev-keys-locker/` — items are labeled `<project> (<env>): <KEY>` (service `dev-keys-locker/<project>/<env>`).
   - **Windows (`Credential Manager → Windows Credentials → Generic Credentials`):** Items are stored as `dev-keys-locker/<project>/<env>/<KEY>`.

---

## 4. Consuming Secrets in Projects & Flutter Apps

### How does a backend or server project consume secrets from `dkl`?
Backend servers and scripts (`Node`, `Python`, `Go`, `Dart` server) read environment variables at runtime (`process.env`, `os.environ`, `Platform.environment`). Launch them with `dkl run` and no `.env` file is needed:

```bash
dkl run --env dev -- npm run dev
```

### How does a Flutter mobile/web/desktop app consume secrets from `dkl`?
Flutter client apps do **not** read your laptop's `Platform.environment` at runtime; they read compile-time configuration via `String.fromEnvironment(...)`:

```dart
const apiBaseUrl = String.fromEnvironment('API_BASE_URL');
const stripePublishableKey = String.fromEnvironment('STRIPE_PK');
```

> **Security rule for client apps:** Only compile client-safe config (`API_BASE_URL`, `STRIPE_PK`, `SENTRY_DSN`) into a Flutter app via `--dart-define`. Keep server/admin secrets (`STRIPE_SECRET_KEY`, DB passwords) on your backend and inject them there with `dkl run`.

To launch a Flutter app with `dkl` today:
```bash
# Option A: Ephemeral file with --dart-define-from-file (auto-deleted on exit)
dkl run --env dev --temp-env --temp-env-path .env.dkl -- \
  flutter run --dart-define-from-file=.env.dkl

# Option B: Pure in-memory shell pass-through (zero temp files)
dkl run --env dev -- sh -c \
  'flutter run --dart-define=API_BASE_URL="$API_BASE_URL" --dart-define=STRIPE_PK="$STRIPE_PK"'
```
*(Milestone 4.1 in [docs/ROADMAP.md](docs/ROADMAP.md) tracks adding a dedicated `dkl flutter-run` command to pass `--dart-define` flags automatically in memory.)*

### How does `dkl` pass env values, and what happens if `--temp-env` fails to delete its temp file?
- **Default (`dkl run -- <cmd>`):** **No file is created on disk.** Secrets move directly from OS Keychain → RAM → `Process.start(..., environment: ...)` with `stdout`/`stderr` scrubbed by `SecretRedactor`.
- **With `--temp-env`:** For tools like Docker Compose that require an env file, `dkl` writes `.env.dkl` (`chmod 600` on POSIX), traps `SIGINT` (`Ctrl+C`), and deletes the file inside a `finally` block when the child process exits.
- **If deletion fails or the process is killed abruptly:**
  - A hard `SIGKILL` (`kill -9`), power loss, or locked file on Windows can leave `.env.dkl` behind.
  - `.aiignore` blocks AI tools from reading `.env.*`, and `dkl scan` flags any leftover `.env.*` files so you catch them right away. *(Milestone 4.5 in [docs/ROADMAP.md](docs/ROADMAP.md) tracks zero-overwriting before delete, `SIGTERM` trapping, and automatic stale-file cleanup.)*

---

## 5. MCP Server (`dkl mcp`) Security

### Why does `dkl` include an MCP server (`dkl mcp`), and how does it help?
Without `.env`, an AI assistant cannot tell whether required keys in `.env.schema` are already configured in your OS Keychain, and tests/migrations that depend on env vars will fail. `dkl mcp` bridges that safely with three tools:
- `list_project_keys`: Returns key names, types, descriptions, and `isSet` status—never values.
- `scan_for_leaks`: Checks the workspace for plaintext `.env` files or leaked tokens.
- `run_with_secrets`: Runs commands with Keychain secrets injected in memory while scrubbing literal, Base64, and URL-encoded secret matches from `stdout`/`stderr`.

### Can an AI agent read real secret values through `dkl mcp`?
**In normal use, no**—`list_project_keys` only accesses metadata, `run_with_secrets` scrubs `stdout`/`stderr` via `SecretRedactor`, and `prod` runs can be gated by Touch ID / Windows Hello (`require_auth_for_prod: true`).

To defend against prompt-injected commands that might try to transform or write secrets to disk before printing them:
1. **Default strict allowlist (`dkl mcp`):** `run_with_secrets` blocks arbitrary executables (`sh -c`, `python3 -c`) unless explicitly listed under `allowed_mcp_commands` in `devkeys.yaml` (or opted in via `--allow-arbitrary`).
2. **Metadata-only mode (`dkl mcp --read-only`):** Hides and disables `run_with_secrets` completely so AI assistants can only check key readiness and scan for leaks.

*(Keep in mind that if an AI assistant also has unrestricted terminal access in your IDE, it could invoke `dkl get` directly unless shell commands require approval.)*

---

## 6. Web UI Security, Flavors & Windows Packaging

### Is saving or revealing secrets through the Flutter Web UI safe from browser inspection?
Today `dkl ui` binds strictly to `127.0.0.1`, requires a per-session 256-bit Bearer token (`#token=` scrubbed immediately from browser history), validates exact-port `Origin`/`Host` headers, and sets `Cache-Control: no-store`.

However, while a secret is being typed or revealed in a browser tab, plaintext values pass through localhost HTTP and browser memory (visible in browser DevTools or to malicious browser extensions). **[docs/ROADMAP.md](docs/ROADMAP.md) (Milestone 2)** tracks eliminating this surface via a **native Flutter Desktop app** (`macos` & `windows`) plus CSP headers, idle auto-lock, clipboard auto-clear, and native OS input prompts.

### How are flavors (`dev`, `qa`, `prod`, etc.) handled?
Currently `devkeys.yaml` stores an `environments` list (defaulting to `dev`, `staging`, `prod`) and accepts custom environment names. **[docs/ROADMAP.md](docs/ROADMAP.md) (Milestone 1)** tracks upgrading this to strict canonical flavor presets (`local`, `dev`, `qa`, `staging`, `prod`), slug validation, selectable Flavor Chips in the UI, `dkl diff`, and a cross-flavor Parity Matrix.

### Can Windows users install `dkl` via an `.exe` installer without Flutter/Dart installed?
Currently [scripts/install.ps1](scripts/install.ps1) builds `dkl.exe` and the Web UI from source (requiring Flutter and Dart). **[docs/ROADMAP.md](docs/ROADMAP.md) (Milestone 3)** tracks publishing a standalone **`DevKeysLocker-Setup-x64.exe`** Inno Setup installer via GitHub Releases so Windows developers can install `dkl.exe` + the Web bundle with zero SDK prerequisites.
