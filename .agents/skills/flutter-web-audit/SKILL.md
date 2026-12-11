---
name: flutter-web-audit
description: >-
  Audits deployed Flutter Web and WebAssembly applications using a cheap-first
  four-tier funnel covering static artifact and Wasm binary inspection, targeted
  Chrome CDP runtime and accessibility checks, white-box size and CPU profiling,
  and owner-split synthesis. Use when auditing a live Flutter web URL,
  diagnosing Wasm bundle bloat, HTTP caching headers, renderer fallback, or
  Flutter web accessibility, or separating app fixes from upstream Flutter or
  Dart issues. Don't use for native Android, iOS, or desktop Flutter apps, or
  non-Flutter websites.
---

# Flutter Web Audit

Run the cheapest deterministic checks first and escalate to Chrome or local
builds only when the previous tier leaves an open question.

## Tier 0: Static Audit (Run First, < 5s, 0 Chrome)

Install once if `flutter_web_audit` is not already on `PATH`:

```sh
dart install 'flutter_web_audit@{git: {url: https://github.com/kevmoo/flutter_web_tools, path: pkgs/flutter_web_audit}}'
```

Run Tier 0 before launching any browser or spawning subagents:

```sh
flutter_web_audit static --json <url>
```

Useful flags: `--allow-private-ips` (localhost/private staging),
`--content-hash` (enforce strict `--web-content-hash` checks when not
auto-detected), `--no-wasm` (JS-only deployments), and `--timeout <seconds>`.

Read the compact JSON output (`needs_tier1_wrapper_resolution`, `wrapper_kind`,
`caching_posture`, `findings`, `payload_sizes`, `wasm_inspection`, `font_audit`,
`source_maps`, `summary`). `caching_posture` summarizes HTTP caching headers on
a four-level scale (`optimal` | `optimizable` | `suboptimal` | `broken`)—for
example, GitHub Pages' fixed `max-age=600` collapses into a single platform
finding (`CH-HOST-01`: `optimizable` with `--web-content-hash`, `suboptimal`
without), reserving `broken` (`fail`) for cache poisoning, SPA HTML rewrites,
HTTP 4xx/5xx errors, or strict `--content-hash` violations. Exit codes: `0` (no
`fail` findings), `1` (`fail` finding or fatal error — including in `audit`
whenever `static_audit` has `fail > 0`, even if `probe_audit` succeeds), `64`
(invalid usage).

Tier 0 already covers wrapper/iframe/Rocket Loader detection, HTTP caching and
COOP/COEP headers (including Firebase Hosting and GitHub Pages host detection),
Brotli/Gzip vs. decoded payload sizes, unused local `canvaskit/` detection,
HTML/viewport/preconnect/metadata checks, Wasm binary inspection (WasmGC
features, unstripped `name` section, platform Unicode/font-fallback vs. app
`importedStringConstants`, embedded base64 TTFs, inline SVG paths, eager grammar
clusters), `FontManifest.json`, and `sourceMappingURL` exposure (including local
workstation path leaks). Stop here when those answer the user's question.

## Tier 1: Live Runtime & Accessibility (Chrome CDP)

Escalate to Chrome CDP only when `needs_tier1_wrapper_resolution` is `true`
(JS-hydrated SPA or wrapper iframe) or when live runtime checks are needed:

```sh
flutter_web_audit probe --json <url>
# Optional warm disk-cache reload + WCAG 1.4.11 focus-ring contrast:
flutter_web_audit probe --json --warm --a11y-focus <url>
# Or run Tier 0 -> Tier 1 end-to-end (auto-follows wrapper iframes):
flutter_web_audit audit --json <url>
```

Useful flags: `--warm` (2-launch cold vs. warm disk-cache comparison),
`--a11y-focus` (WCAG 1.4.11 / 2.4.7 canvas focus-ring contrast),
`--viewport <WxH>` (default `1440x900`), `--chrome-binary <path>`,
`--allow-private-ips`, and `--timeout <seconds>` (default `25`).

Tier 1 automates cold/warm boot timing, top cold-boot network asset offenders
(`cold_boot.top_assets`), active renderer fingerprinting (`skwasm` vs.
`canvaskit`, `crossOriginIsolated`), `<flt-semantics-placeholder>` activation +
AX tree checks (including unlabeled focusable interactive AXNodes and `<24x24px`
WCAG 2.5.8 hit targets), `<flt-text-editing-host>` off-screen IME checks, and
CDP keyboard-trap / `silentReparentBlur` detection.

When an audited app exposes multiple tabs, routes, or visual themes, note that
Tier 1 probes the initial view only; inspect secondary tabs/themes separately if
foreground/background text contrast (WCAG 1.4.3) is in scope.

> [!NOTE]
>
> Headless Chrome renders with software SwiftShader. `probe` and `audit` tag
> software rendering and downgrade software long-task stalls; never cite
> headless frame times or FPS as hardware GPU performance.

## Tier 2: White-Box Source Only

Run only when local Flutter source is available, triggering only the sub-pass
indicated by Tier 0 or Tier 1 findings:

- **Static bundle size attribution**: run
  `flutter build web --wasm --source-maps --no-strip-wasm` and inspect output in
  Dart DevTools App Size.
- **Post-compile WasmGC zero-hit coverage walk (`wasm_walk`)**: trigger when
  Tier 0 shows unexplained `Code`-section size—either `SZ-01`
  (`largeMainWasmPayload`) fires or `wasm_inspection.section_bytes.Code`
  dominates decoded `main.dart.wasm` (`>= 60%` or `> 2 MiB` decoded) and
  string/data findings (`WI-04`–`WI-08`) do not explain the excess. Source-level
  coverage probes distort TFA/Binaryen tree shaking; use
  [wasm_walk](https://github.com/kevmoo/flutter_web_tools/tree/main/pkgs/wasm_walk)
  post-compile instead:

  ```sh
  dart install 'wasm_walk@{git: {url: https://github.com/kevmoo/flutter_web_tools, path: pkgs/wasm_walk}}'
  flutter build web --wasm --source-maps --no-strip-wasm
  wasm_walk instrument \
    --input build/web/main.dart.wasm \
    --output build/web_walk/main.dart.wasm \
    --manifest build/web_walk/probe_manifest.json
  wasm_walk serve --dir build/web_walk --port 8080 --snapshot-dir build/web_walk/snaps
  wasm_walk report \
    --manifest build/web_walk/probe_manifest.json \
    --snapshot build/web_walk/snaps/boot.bin \
    --out-dir build/web_walk/treemaps
  ```

- **Assets & build hooks**: subset or defer fonts, compress images/SVGs, or
  lazy-load heavy grammars/locales flagged by `wasm_inspection` or `font_audit`.
- **CPU & frame profiling (`flutter_web_perf`)**: use
  [flutter_web_perf](https://github.com/kevmoo/flutter_web_tools/tree/main/pkgs/flutter_web_perf)
  for `--no-strip-wasm` V8 CPU profiles, Perfetto trace analysis, and WAT
  disassembly:

  ```sh
  dart install 'flutter_web_perf@{git: {url: https://github.com/kevmoo/flutter_web_tools, path: pkgs/flutter_web_perf}}'
  ```

## Tier 3: Owner-Split Synthesis

Avoid premature multi-worker fan-out; complete Tier 0 (and targeted Tier 1 when
required) in one pass before delegating deep Tier 2 dives.

Group final findings cleanly into two sections matching Tier 0/1 `owner` values:

1. **App-Actionable Wins (`owner: "app"`)**: rank by KB saved, ms saved, or WCAG
   impact, with concrete fixes.
2. **Platform Rough Edges (`owner: "platform"`)**: deduplicate against existing
   `flutter/flutter` and `dart-lang/sdk` issues (citing `upstream_issue` when
   present) rather than blaming application code.
