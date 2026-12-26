# System Upkeep (`upkeep`)

`upkeep` is a cross-platform system status checker and updater designed to run
across diverse machine environments (Mac workstation, home Linux box with
`ujust`, corp Linux box).

It provides a unified terminal interface (and an AI-agent skill wrapper) to
check the status of core dev tools in parallel and interactively apply updates.

> [!NOTE]
>
> This is a personal tool embedded in `personal_dotfiles`. The default set of
> upkeepers is currently **hard-coded** and wired to this author's machines (see
> [Upkeepers](#2-upkeepers)). Making it configurable and generally useful is
> tracked in the repo's issues (Stages 1–3).

---

## Install

`upkeep` is installed as a local app bundle via `dart install` (and kept fresh
by its own `dart_install` upkeeper):

```bash
dart install "$HOME/.config/upkeep"
```

---

## 1. Architecture & Design Decisions

| Decision Area               | Selected Approach                                                   | Key Benefit                                                                                                                                                                                                                                                                  |
| :-------------------------- | :------------------------------------------------------------------ | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Language & Location**     | Dart package embedded inside `personal_dotfiles` (`.config/upkeep`) | Fast execution, cross-platform, versioned directly with the dotfiles.                                                                                                                                                                                                        |
| **Concurrency Model**       | `Future.wait` parallel async checkers                               | All subsystem status checks run concurrently rather than as sequential shell calls.                                                                                                                                                                                          |
| **Interaction Model**       | Interactive multi-select checkboxes (`upkeep update` with no flags) | Scans state in parallel, prints a summary table, then prompts to pick which outdated tools to upgrade.                                                                                                                                                                       |
| **Host Profiling**          | Per-adapter `isSupported()` + `Platform` checks                     | Each upkeeper decides at runtime whether it applies to the current host (`Platform.isMacOS`, `Platform.isLinux`, cloudtop / gLinux detection, tool detection). Adapters that don't apply are skipped (e.g. `brew`, `brewfile`, and `vscode` automatically skip on cloudtop). |
| **Agent Skill Integration** | CLI + `upkeep check --json` + agent skill wrapper                   | LLMs can invoke `upkeep check --json` to inspect state non-destructively, or run `upkeep update --yes` unattended.                                                                                                                                                           |

---

## 2. Upkeepers

Registered in `lib/src/runner.dart` (`UpkeepRunner`). Each is gated by
`isSupported()`, so only the ones relevant to the current host run.

```mermaid
flowchart TD
    A[upkeep command] --> B[UpkeepRunner]
    B -->|Future.wait, isSupported| C[Upkeepers]
    C --> C1[brew / brewfile / mise / js_hygiene]
    C --> C2[dart_install / dart_pub_global / flutter-repo-outdated]
    C --> C3[dotfiles / dotfiles-corp / local_bin / skills]
    C --> C4[os]
    C --> C5[dolt / guacamole / termui / vscode]
```

| ID                      | Purpose                                                                                                                                                                                                                                                                                             |
| :---------------------- | :-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `brew`                  | Homebrew packages — audits installed vs. expected, flags orphaned `lib/node_modules` when Homebrew has no `node` formula, runs `brew upgrade` / `brew cleanup` (automatically skipped on cloudtop).                                                                                                 |
| `brewfile`              | Reconciles `~/.config/brew/Brewfile.shared` + `Brewfile.mac` / `Brewfile.linux` (automatically skipped on cloudtop).                                                                                                                                                                                |
| `mise`                  | Checks `mise outdated --json`, `mise ls --prunable --json`, and `mise audit --json`; runs `mise upgrade`, `mise prune -y`, and `mise cache prune`.                                                                                                                                                  |
| `js_hygiene`            | Two-tier Node/JS hygiene — auto-cleans aged `~/.npm/_npx`, unreachable `~/.cache/aube/virtual-store`, dangling `mise` `npm-*` symlinks, and bundled `npm` in `emsdk` Node toolchains; triages orphaned `~/.yarn`, lagging bundled `npm`, and dormant `node_modules` (>14d) across `~/github` and `~/.config/upkeep/js_hygiene_roots*` (`upkeep update js_hygiene --cleanup` reaps gitignored ones). |
| `dart_install`          | Audits `dart install` app bundles (hosted / git / path) against pub.dev, `git ls-remote`, or the local checkout, and reinstalls outdated ones. Runs before `dotfiles` so updated binaries land ahead of new shims.                                                                                  |
| `dotfiles`              | `git fetch` on `personal_dotfiles`; pulls (`--ff-only` when not ahead, `--rebase --autostash` when local edits match `@{u}`) and reconciles skill symlinks.                                                                                                                                         |
| `dotfiles-corp`         | Private corp dotfiles bare repo (`~/.dotfiles-corp`, gLinux/cloudtop only) — checks dirty state, upstream sync, and optional `~/.local/bin/dotcorp-upkeep-hook`; updates via `git pull --rebase`, `git push`, and hook update.                                                                      |
| `local_bin`             | Audits `~/.local/bin` for untracked scripts/binaries and broken symlinks against `~/.dotfiles`, `~/.dotfiles-corp`, and `~/.config/upkeep/local_bin_allowlist*`.                                                                                                                                    |
| `guacamole`             | Apache Guacamole (personal Linux host).                                                                                                                                                                                                                                                             |
| `termui`                | TermUI Cast & `fterm` (`~/.local/share/termui-cast/` on Linux) — tracks latest stable `fterm-v*` release on `jtmcdole/termui`, reports FYI commits behind `main`, and swaps release tarballs with rollback.                                                                                         |
| `skills`                | Compares `.skill-lock.json` hashes to source repo trees via `gh api` (`needsTriage`); routine `update` reconciles symlinks only, while explicit `upkeep update skills` runs `npx skills update` in an ephemeral `npm_config_cache`.                                                                 |
| `dart_pub_global`       | Audits legacy `dart pub global list` packages (`needsTriage`), recommending migration to `dart install`; `upkeep update dart_pub_global` deactivates them.                                                                                                                                          |
| `flutter-repo-outdated` | Tracks the local Flutter git checkout (`FLUTTER_ROOT`/`FLUTTER_HOME`, `PATH`, or `~/github/flutter`) against `origin/master` or `origin/main`; updates via `git pull --ff-only` and runs `flutter doctor`.                                                                                          |
| `os`                    | OS updates — `ujust update` on home Linux (`ostree`); on gLinux/cloudtop checks `gcertstatus`, `/var/run/reboot-required`, and `glinux-updater --check`, updating via `gcert` and `sudo glinux-updater -vF`; skipped on macOS.                                                                      |
| `dolt`                  | Dolt binary upkeep (`~/go/bin/dolt`). On cloudtop, dynamically bypasses Homebrew checks and installs/upgrades directly via `go install`.                                                                                                                                                            |
| `vscode`                | VS Code extension and settings symlink updates (automatically skipped on cloudtop).                                                                                                                                                                                                                 |

> Several upkeepers (`dotfiles-corp`, `guacamole`, `termui`, `dolt`, `os`,
> `skills`, `vscode`) are specific to this author's setup. `isSupported()`
> dynamically hides them on hosts where they don't apply (for example, `brew`,
> `brewfile`, and `vscode` skip when running on cloudtop/gLinux, while `dolt`
> adapts to use `go install` directly).

---

## 3. CLI

`upkeep` uses a subcommand interface (`package:args` `CommandRunner`).

| Command            | Description                                                                        |
| :----------------- | :--------------------------------------------------------------------------------- |
| `upkeep check`     | Non-destructive status scan; renders a status table.                               |
| `upkeep update`    | Checks status, then applies updates (interactive by default).                      |
| `upkeep audit`     | Audits sync and branch status of local git repos (defaults to `~/github/kevmoo`).  |
| `upkeep triage`    | Interactive Brewfile package management.                                           |
| `upkeep list`      | Lists registered upkeepers and host-support status.                                |
| `upkeep --version` | Prints the version.                                                                |

**`check` flags:** `--json` (machine-readable output), `-i`/`--interactive`,
`-k`/`--keeper <id,…>`, plus positional IDs. **`update` flags:** `-y`/`--yes`
(apply all outdated non-interactively), `-k`/`--keeper <id,…>`, `--verbose`,
`--cleanup` (removes unmanaged Brewfile packages when targeting `brewfile`, or
dormant gitignored repo `node_modules` when targeting `js_hygiene`), plus
positional IDs. **`audit` flags:** `-s`/`--sync` (fast-forward pull tracking
branch if behind), `-w`/`--write` (write results table to `<dir>/README.md`),
plus optional positional `<dir>`. **`list` flags:** `--json` (machine-readable
output).

```bash
upkeep check                         # status table for all supported upkeepers
upkeep check --json                  # machine-readable status (for agents)
upkeep check brew mise               # only these; also: upkeep check -k brew,mise
upkeep update                        # interactive multi-select of outdated items
upkeep update --yes                  # update everything outdated, no prompts
upkeep update brew                   # update a specific upkeeper
upkeep update brewfile --cleanup     # remove unmanaged Brewfile packages
upkeep update js_hygiene --cleanup   # reap dormant gitignored repo node_modules
upkeep audit --sync                  # audit ~/github/kevmoo and ff-pull behind repos
upkeep list --json                   # registered upkeepers + support status as JSON
```

### `upkeep check --json` sample

```json
{
  "version": "0.1.0",
  "hostname": "kevmoo-mac",
  "platform": "macos",
  "upkeepers": [
    {
      "id": "brew",
      "displayName": "Homebrew Packages & Environment",
      "state": "outdated",
      "summary": "14 outdated, 7 missing from Brewfile"
    },
    {
      "id": "mise",
      "displayName": "Mise Tool Versions",
      "state": "outdated",
      "summary": "3 tool version(s) outdated"
    },
    {
      "id": "dotfiles",
      "displayName": "Personal Dotfiles Repository",
      "state": "upToDate",
      "summary": "Dotfiles repository is up to date"
    },
    {
      "id": "skills",
      "displayName": "Agent Skills",
      "state": "upToDate",
      "summary": "Agent skills up to date"
    },
    {
      "id": "dart_install",
      "displayName": "Dart Install Binaries & Tools",
      "state": "outdated",
      "summary": "1 tool(s) outdated (kevmoo_scripts)"
    }
  ]
}
```

---

## 4. Project Directory Structure

```
.config/upkeep/
├── README.md
├── pubspec.yaml
├── analysis_options.yaml
├── bin/
│   └── upkeep.dart
├── lib/
│   ├── upkeep.dart
│   └── src/
│       ├── models.dart
│       ├── runner.dart
│       ├── utils.dart
│       ├── commands/
│       │   ├── commands.dart
│       │   ├── audit_command.dart
│       │   ├── check_command.dart
│       │   ├── update_command.dart
│       │   ├── triage_command.dart
│       │   └── list_command.dart
│       ├── ui/
│       │   ├── table_formatter.dart
│       │   └── interactive_select.dart
│       └── upkeepers/
│           ├── upkeeper.dart
│           ├── upkeepers.dart
│           ├── brew_upkeeper.dart
│           ├── brewfile_upkeeper.dart
│           ├── mise_upkeeper.dart
│           ├── js_hygiene_upkeeper.dart
│           ├── dart_install_upkeeper.dart
│           ├── dotfiles_upkeeper.dart
│           ├── dotfiles_corp_upkeeper.dart
│           ├── local_bin_upkeeper.dart
│           ├── guacamole_upkeeper.dart
│           ├── termui_upkeeper.dart
│           ├── skills_upkeeper.dart
│           ├── dart_pub_global_upkeeper.dart
│           ├── flutter_repo_upkeeper.dart
│           ├── os_upkeeper.dart
│           ├── dolt_upkeeper.dart
│           └── vscode_upkeeper.dart
└── test/
    └── *_test.dart
```
