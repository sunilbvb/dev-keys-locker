# Dev Keys Locker (`dkl`)

**AI-safe local secrets manager for developers** — built in **Dart** and **Flutter Web**, backed natively by **macOS Keychain** and **Windows Credential Manager**.

## Why Dev Keys Locker?

AI coding assistants (Antigravity, Cursor, Claude Code, Copilot, Windsurf) read project files by default. If your API tokens and DB credentials sit in a plaintext `.env` file, they enter the LLM context window and logs.

**Dev Keys Locker solves this in three layers:**
1. **Native OS Keychains Only:** Real values live in **macOS Keychain** or **Windows Credential Manager** (`dev-keys-locker/<project>/<env>/<KEY>`), never in plaintext `.env` files on disk.
2. **AI-Safe `.env.schema`:** Your repository keeps `.env.schema` (key names, types, descriptions, and `locker://project/env/KEY` URIs) so AI agents understand your app's configuration without ever seeing real secret values.
3. **In-Memory Runtime Injection + Log Redaction:** `dkl run -- <cmd>` injects secrets directly into child process memory and scrubs `stdout`/`stderr` (`[REDACTED:KEY]`) so secrets never leak into terminal logs or agent tool outputs.

---

## Architecture

- **`packages/dkl_core`**: Models (`SecretRef`, `SecretMetadata`, `SchemaEntry`, `ProjectConfig`), `.env` & `.env.schema` parser/formatter, `SecretRedactor` (literal, Base64, and URL-encoded stream scrubbing), and `SecretScanner`.
- **`packages/dkl_keystore`**: Cross-platform OS vault abstraction:
  - `MacOsKeychainStore`: `/usr/bin/security -i` (stdin hex mode — zero secrets in process argv) + `dump-keychain` enumeration.
  - `WindowsCredManStore`: Pure `dart:ffi` via `package:win32` (`CredWrite`, `CredRead`, `CredEnumerateW`, `CredDelete`).
  - `BiometricGate`: Optional Touch ID (`LocalAuthentication`) and Windows Hello (`UserConsentVerifier`) gating for `prod`.
- **`packages/dkl_server`**: Loopback `shelf` HTTP server (`127.0.0.1` only) with per-session 256-bit Bearer token auth (constant-time check), exact-port `Origin`/`Host` validation, `no-store` headers, environment cloning, and static hosting for the Flutter Web UI.
- **`packages/dkl_cli`**: `dkl` CLI (`init`, `set`, `get`, `delete`, `list [--all]`, `projects`, `import`, `run`, `scan`, `doctor`, `ui`, `mcp`).
- **`apps/dkl_web`**: Responsive Flutter Web dashboard for managing real-time projects (register/unregister), environments (`dev`/`staging`/`prod`, clone env), masked/revealable keys, drag-and-drop `.env` imports, `.env.schema` previews, and leak scans.

---

## Quick Start

### 1. Global Install (Recommended — works from any project folder)
**macOS:**
```bash
chmod +x scripts/install.sh
./scripts/install.sh
```
**Windows (PowerShell):**
```powershell
.\scripts\install.ps1
```
This builds the Flutter Web bundle into `~/.dev-keys-locker/web` and installs `dkl` (`dkl.exe`) so you can run `dkl ui` from any project directory.

### 2. Manual Build (from source)
```bash
flutter pub get
cd apps/dkl_web && flutter build web --release && cd ../..
dart compile exe packages/dkl_cli/bin/dkl.dart -o bin/dkl
```

### 3. Use in any real-time developer project
```bash
# Inside your project folder (creates devkeys.yaml, .env.schema, .aiignore, .cursor/rules/secrets.mdc, AGENTS.md):
dkl init --name my-saas-api

# Migrate existing plaintext .env into OS Keychain & shred .env:
dkl import .env --shred

# Launch the Flutter Web control panel (supports drag-and-drop .env import):
dkl ui

# Run your app with secrets injected in memory & stdout/stderr scrubbed:
dkl run --env dev -- npm run dev

# Or generate an ephemeral env file that shreds automatically on exit (for Docker Compose, etc.):
dkl run --env dev --temp-env --temp-env-path .env.runtime -- docker compose --env-file .env.runtime up

# Gate prod runs with Touch ID / Windows Hello:
dkl run --env prod --require-auth -- ./deploy.sh

# Check repo for accidental secret leaks:
dkl scan

# List keys in the current project or across the entire workspace/Keychain:
dkl list
dkl list --all
dkl projects

# Verify OS Keychain, Web UI bundle, project safety files & print MCP config:
dkl doctor
```

### 4. How `.env`, `.env.schema` & Consuming Apps Work
- **With an existing `.env`:** Run `dkl import .env --shred` to move all values into your OS Keychain, generate AI-safe `.env.schema` + `.env.example`, and delete the plaintext `.env` file.
- **Without `.env` or `.env.schema`:** `dkl` still works—keys stored via `dkl set` or `dkl ui` live in your OS Keychain under the project name (defaulting to the current directory name and `dev` environment), and `dkl run` injects them without requiring `.env.schema`.
- **Backend / Server apps (`Node`, `Python`, `Go`, `Dart`):** Launch via `dkl run --env dev -- <cmd>` to inject secrets directly into child-process memory with zero files written to disk.
- **Flutter client apps (`--dart-define-from-file`):** Pass Keychain values via an ephemeral file that shreds on exit:
  ```bash
  dkl run --env dev --temp-env --temp-env-path .env.dkl -- \
    flutter run --dart-define-from-file=.env.dkl
  ```
  *(Note: on a hard `SIGKILL` crash or file lock, delete any leftover `.env.dkl`; `dkl scan` detects uncleaned `.env.*` files.)*

### 5. Optional AI-Safe MCP Server
Configure your AI assistant to run `dkl mcp` over stdio to grant access to:
- `list_project_keys` (schema + Keychain status, never values)
- `scan_for_leaks`
- `run_with_secrets` (in-memory injection + redacted output; restricted by default to `allowed_mcp_commands` in `devkeys.yaml`)

Example `devkeys.yaml` allowlist:
```yaml
name: my-saas-api
default_environment: dev
require_auth_for_prod: true
allowed_mcp_commands:
  test: dart test
  analyze: dart analyze
```

Modes:
- `dkl mcp` — strict allowlist mode (only executes named commands configured under `allowed_mcp_commands` in `devkeys.yaml`)
- `dkl mcp --read-only` — metadata-only mode (`list_project_keys` + `scan_for_leaks` only; `run_with_secrets` disabled)
- `dkl mcp --allow-arbitrary` — opt-in arbitrary command execution (still redacted and `prod`-gated)

---

## Documentation & Roadmap

- **[FAQ.md](FAQ.md):** Detailed developer Q&A covering `.env` / `.env.schema`, Flutter `--dart-define` integration, inspecting Keychain values, `--temp-env`, and `dkl mcp` security.
- **[docs/ROADMAP.md](docs/ROADMAP.md):** Planned milestones (canonical flavors & parity matrix, native Flutter Desktop / zero-browser-exposure mode, Windows `.exe` Inno Setup installer, `--dart-define` bridge, and encrypted backups).
