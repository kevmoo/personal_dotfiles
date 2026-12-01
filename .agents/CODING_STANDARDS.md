# Coding Standards

## Published Package `-wip` Bumps & Releases (`pubspec.yaml` & `CHANGELOG.md`)

1. Whenever modifying _any_ file (`lib/`, `bin/`, `test/`, `tool/`, `README.md`,
   `pubspec.yaml`, `CHANGELOG.md`) in a published package
   (`publish_to != 'none'` and already published on `pub.dev`) at a released
   version (`0.15.7`), **unconditionally** bump to `-wip` (`0.15.8-wip`) and
   prepend `## 0.15.8-wip` in `CHANGELOG.md` (unless explicitly asked to cut a
   single-PR release, or only fixing historical `CHANGELOG.md` typos/misplaced
   entries). **Never** append new changes under an already-published `## X.Y.Z`
   section (only touch historical sections to fix typos or misplaced entries).
   Never-published packages (`0.1.0-wip` with `- Initial release.` /
   `- First release.`) do not accumulate per-PR `CHANGELOG.md` bullets prior to
   first `pub.dev` publication.
2. **New Feature / Public API -> Minor `-wip` (`X.(Y+1).0-wip` for `X >= 1`,
   `0.Y.(Z+1)-wip` for `0.Y.Z`)**: Whenever a change adds a new non-breaking
   public feature, API, or `pubspec.yaml` `executables:` entry, bump to the next
   **minor** `-wip` version (`3.1.2` or `3.1.3-wip` -> `3.2.0-wip`; for `0.Y.Z`
   pre-v1 packages where `^0.Y.Z` caps at `<0.(Y+1).0`, use `0.Y.(Z+1)-wip`) in
   both `pubspec.yaml` and `CHANGELOG.md` (promoting any unreleased patch `-wip`
   heading).
3. **Breaking Change / Removed Public API -> Major `-wip` (`(X+1).0.0-wip` for
   `X >= 1`, `0.(Y+1).0-wip` for `0.Y.Z`)**: Whenever a change removes or
   incompatibly alters a public API (`api.txt` removal/signature change), CLI
   flag, config key, or removes/renames a `pubspec.yaml` `executables:` entry,
   bump to the next **major** `-wip` version (`6.3.0` or `6.3.1-wip` ->
   `7.0.0-wip`; for `0.Y.Z` pre-v1 packages, `0.3.1` -> `0.4.0-wip`) in both
   `pubspec.yaml` and `CHANGELOG.md` (promoting any unreleased patch/minor
   `-wip` heading).
4. **Never document user-invisible changes in `CHANGELOG.md`**: Add changelog
   bullets strictly for user-visible feature, public API, CLI, behavior,
   `environment.sdk:`, or runtime `dependencies:` changes. Do **not** add
   changelog entries for internal refactorings, cognitive complexity reductions,
   `file_split` module splits, private helper extractions,
   `test/`/`tool/`/`README.md` edits, or `pubspec.yaml`
   `dev_dependencies:`/`dependency_overrides:`/`resolution:`/`topics:`/`issue_tracker:`
   edits—bumping the version to `-wip` is fine when needed, and leaving
   `CHANGELOG.md` unchanged (if already at `-wip`) or with an empty
   `## <ver>-wip` heading is expected when there are no user-visible changes. In
   `package:firehose` repositories (`health / changelog`), apply the
   `skip-changelog-check` PR label when a package is already at `-wip` and a PR
   touches `lib/`, `bin/`, or `pubspec.yaml` without user-visible changes.
   Unreleased bullets under `## <ver>-wip` may be edited in place, coalesced
   across PRs (e.g., updating `* Require Dart ^3.7.0.` to
   `* Require Dart ^3.9.0.`), or deleted if an unreleased change is reverted
   before publication. Copy the repo's BSD license header into any newly created
   `.dart` file.
5. **Publishing via GitHub Releases (`dart-lang/ecosystem` `publish.yaml`)**: In
   repositories using `dart-lang/ecosystem/.github/workflows/publish.yaml`
   (`package:firehose`, paired with `health.yaml`, `post_summaries.yaml`, and
   `write-comments: false` for fork-safe PR comments), never push a bare Git tag
   (`git tag && git push`), which triggers `pub.dev` publication without
   creating a GitHub Release. Instead, after merging the release PR to `main`
   (and after gating via `ask_question`), parse the URL-encoded `tag`, `title`
   (`package:<pkg> v<ver>`), and `body` from the `releases/new?` link in the
   PR's `## Package publishing` bot comment (falling back to the `## <ver>`
   section of `CHANGELOG.md`) and run:
   `gh release create <tag> --target <merge_sha> --title "package:<pkg> v<ver>" --notes-file - << 'EOF' ... EOF`
   (omit `--target` when attaching a GitHub Release to an already-pushed tag).
   `gh release create` atomically creates both the formatted GitHub Release and
   the remote tag that triggers `publish.yaml`.
6. **Structured `CHANGELOG.md` Edits, Sibling Constraints & Pre-Publish
   Dry-Run**: Edit `CHANGELOG.md` strictly with structured file-edit tools
   (never `sed` or `awk`, which corrupt blank-line spacing around `##` headings
   and bullets) and run `mdf`. In monorepo workspaces, keep sibling package
   dependency bounds at the lowest compatible `^min` rather than bumping to an
   unreleased sibling version (which forces workspace-wide
   `dependency_overrides:` and breaks standalone resolution). Before opening a
   release PR or updating migration/golden `.expect` fixtures, verify fixture
   `analysis_options.yaml` lint parity and run `dart pub publish --dry-run`
   (plus `kscripts pr-check` in personal repos).

## Architecture: "Deep Externally, Pure Internally"

<!-- SPOT_DEF: dart-complexity-and-helpers -->

- **Public Package / Subsystem Boundary (`lib/<pkg>.dart` & `api.txt`)**: Must
  be **Deep**. Export only top-level orchestrators, immutable configuration
  value objects, and result records. Hide AST walkers, SQL builders, and parser
  helpers inside `lib/src/` (never re-exported in `lib/<pkg>.dart`). Use
  explicit `export 'src/...' show ...;` **only in public `lib/<pkg>.dart`
  entrypoints**; when splitting an internal `lib/src/` file, update internal
  `import` sites directly rather than leaving `export ... show` bridge shims
  inside `lib/src/` files (which obscure symbol provenance and risk circular
  imports).
- **Public API Surface Verification (`dart run api_summary@^1.1.0`)**: After any
  file split or refactoring in a Dart package (Dart 3.12+ remote package
  runner—zero `pubspec.yaml` edits or global install required):
  - If `api.txt` is tracked: run `dart run api_summary@^1.1.0 --check` and
    require exit code `0`.
  - If `api.txt` is not tracked: capture
    `dart run api_summary@^1.1.0 -o /tmp/api_before.txt` before refactoring and
    `diff -u /tmp/api_before.txt /tmp/api_after.txt` after, requiring zero diff
    unless a public API change was requested.
- **Internal Decomposition & Shallow-Helper Guardrail (`lib/src/`)**: **Stop
  rule:** only declarations above `cognitive_complexity` 15 (production) or 40
  (`_test.dart`) are work items; stop once the max is `<= 15` (Target Zone
  `8–15`, not `0`). On borderline functions (`CC 16–22`), exhaust in-place and
  cross-method simplifications first (shared `FanIn >= 2` helpers, promoting
  multi-branch nested closures, coalescing identical-return branches, folding
  twin blocks into 2-element loops, hoisting outer-scope loop invariants) and
  never extract single-caller helpers at `callNestingDepth == 0` (`0` net file
  CC saved) or asymmetrically extract one arm of a peer dispatch. When
  decomposing, forbid stateful `_Populator` / `_Runner` classes that mutate
  caller collections in-place; require **file-private pure functions
  (`_computeX(input) -> output`)** with zero out-parameters and `<= 4`
  parameters (`<= 3` preferred, `sliceScoreAtRoot >= 3`). Treat
  `cognitive_complexity:shallow` findings as advisory; benchmark hot per-element
  inner loops (2D matrix/grid, pixel, byte, token kernels) and keep them inline
  with `// cognitive_complexity:ignore <reason>`. Details: the
  `dart-cognitive-complexity` skill.

<!-- END_SPOT_DEF: dart-complexity-and-helpers -->

<!-- SPOT_DEF: dart-load-bearing-boundaries -->

- **Load-Bearing Library Boundary Rule (`part` / `part of` vs. Separate
  Libraries)**:
  - **Core Principle**: Prefer the boundary the language compiler enforces
    (library privacy + class modifiers) over one an annotation suggests
    (`@internal`, which is only an analyzer lint and still leaks into `api.txt`
    when attached to a member of an exported `PublicClass`).
  - **Tier 1 — Standalone `lib/src/` Library (Default When Boundary Is Not
    Load-Bearing)**: Extract declarations into a separate library under
    `lib/src/` with explicit `import` / `show` **only** when the cut requires
    **zero** visibility widening (`0` cross-cut `_private` member accesses) and
    crosses **zero** library-scoped class modifier boundaries (`sealed`,
    `final`, `interface`, `base`, or private generative constructors `._()`).
  - **Tier 2 — `part` / `part of` (Preferred When the Library Boundary Is
    Load-Bearing)**: Whenever multiple types require privileged library-level
    access to each other—such as subtyping a `sealed`, `final`, `interface`, or
    `base` class/mixin, calling a private constructor `._()` for subtype
    capability, or accessing `_private` members on a public or shared
    class—**keep them in the same library using `part` / `part of`**. Never
    force tightly privileged types into a single giant file just to avoid
    `part`, and never widen `PublicClass._member` to `@internal` just to split
    libraries.

<!-- END_SPOT_DEF: dart-load-bearing-boundaries -->

- **Transitive Public API Reachability (`lib/src/` Pruning)**: Before deleting,
  renaming, or privatizing a declaration in `lib/src/` (especially in packages
  without `api.txt`), trace transitive return types, parameter types, type
  bounds, and superinterfaces of all exported `lib/` APIs—a `lib/src/` type
  exposed by a public getter or method signature is part of the public consumer
  surface even without a direct `export` directive.

<!-- SPOT_DEF: dart-inquisitor-dismissal-filters -->

- **Dart Inquisitorial Review Dismissal Filters (`[DISMISSED: DART_THEATER]`)**:
  - **Exhaustive `switch` vs. Lookup Map Theater**: Never replace an exhaustive
    Dart 3 `switch` statement or `switch` expression over an `enum` or
    `sealed class` with a `Map<Enum, Handler>` lookup table or polymorphic
    Strategy class (which destroys compile-time exhaustiveness checking and adds
    heap allocation).
  - **Low-Cognitive-Complexity Split Theater**: Never split a Dart function
    whose AST `cognitive_complexity` score is `<= 15` (production) or `<= 40`
    (`_test.dart`) solely because of line count (`~50 lines`) or multi-phase
    procedural structure.
  - **High-Arity / Shallow Helper Extraction Theater**: Never extract a private
    helper that requires `>= 4` parameters (`HIGH_ARITY`), returns a
    record/tuple of mutated local state, or would be flagged by
    `cognitive_complexity:shallow` (`SAFE_INLINE`, `MICRO_HELPER`, `SIG_HEAVY`,
    `LOW_COMPLEXITY_PAYOFF`).
  - **Modern Dart 3.14+ Syntax (Primary Constructors)**: Never flag valid Dart
    `3.14+` primary constructor declarations (`class Foo(this.x)`,
    `final class _Foo(final T x)`, `final class const _Bar()`,
    `enum Kind(this.label)`) or `new(...)` / `const new(...)` constructor heads
    as syntax errors when the package SDK constraint is `>= 3.14.0` (or the
    `primary-constructors` experiment is enabled).
  - **Foreign-Language Idiom & Unverified Linter Duplication**: Never recommend
    `kConstantName` (instead of `lowerCamelCase`), explicit `break;` inside Dart
    3 `switch` cases, `sprintf`/string builders for single-expression string
    interpolation, or manual null checks where null-aware operators (`?.`, `??`,
    `??=`) or pattern matching (`if (x case final y?)`) already apply; do not
    flag unused imports, dead variables, or formatting issues already enforced
    by `dart analyze` and `dart format` unless corroborated by static analysis
    tools (`undead --suggest-private`, `dedupe`, `cognitive_complexity`).

<!-- END_SPOT_DEF: dart-inquisitor-dismissal-filters -->

## Testing & Verification

<!-- SPOT_DEF: dart-test-hermeticity -->

- **Test Seam Discipline (Package Integration vs. `lib/src/` Unit Tests)**:
  - **Package-Level & Integration Tests**: Import `package:<pkg>/<pkg>.dart`
    (the public entrypoint seam) and keep `lib/<pkg>.dart` exports strictly
    scoped to public consumers.
  - **Subsystem Unit Tests (`lib/src/`)**: Import internal **deep modules**
    (`package:<pkg>/src/<subsystem>.dart`)—such as unexported parsers, state
    machines, data models, or algorithms with simple interfaces and rich
    internal behavior—to unit-test edge cases directly; test thin single-caller
    helpers through their owning module's entrypoint.
- **Real Implementations & First-Party Fakes ("Tests That Can Fail")**: Exercise
  real dependencies and first-party fakes so tests fail when production
  contracts break—use `package:test_descriptor` (`d.sandbox`, `d.dir`, `d.file`)
  or `Directory.systemTemp.createTempSync()` (always registered with
  `addTearDown(() => tempDir.deleteSync(recursive: true))`) for filesystem I/O,
  in-memory databases or loopback `HttpServer` instances for services,
  `package:http/testing.dart` (`MockClient`) for HTTP, hand-written fakes/stubs
  for custom interfaces, and `@TestOn('browser')` for DOM and JS/Wasm interop.
- **Deterministic Async & Matcher Diagnostics (`fakeAsync` &
  `package:checks`)**: Avoid real `await Future.delayed(...)` sleeps in unit
  tests (which cause flakiness and slow test suites); prefer `fakeAsync`
  (`package:fake_async`), controllable `Completer`s, or injected clock/runner
  callbacks. Verify `Stream` expectations with `emitsInOrder` / `expectLater`
  rather than unawaited `stream.listen(expectAsync1(...))` without error
  propagation, and prefer specific matchers
  (`throwsA(isA<StateError>().having((e) => e.message, 'message', contains('...')))`,
  `completion(...)`, `unorderedEquals(...)`) over `expect(x == y, isTrue)` or
  manual `try { ...; fail('...'); } catch (e) {}` blocks.

<!-- END_SPOT_DEF: dart-test-hermeticity -->

<!-- SPOT_DEF: dart-test-no-change-detectors -->

- **Behavioral, Structural & Relational Assertions (No Change-Detector Tests)**:
  - **Test Consumer Behavior on Synthetic Inputs**: Assert observable outputs,
    state transitions, and boundary conditions of the code that _consumes_
    constants, configs, and models using synthetic unit inputs (e.g., passing
    280 vs. 281 characters into a validator, or passing synthetic temp
    directories into a repo classifier) rather than writing tautological
    change-detector tests that echo constant literals, pin item membership in
    static config sets (`publishedPackages.contains('foo')`), hard-code named
    production entities (`classifyRepo('specific-repo')`), or substring-match
    literal action names, CLI flags, or pinned tool versions/SHAs inside a
    single static template constant. When updating a config set, template
    constant, or dataset causes an existing change-detector assertion to fail,
    **delete** the change-detector assertion rather than updating its literal to
    match.
  - **Assert Structural & Relational Invariants on Live Data & Templates**: When
    testing live catalogs, JSON datasets, registries, or canonical templates
    that evolve independently of logic, assert **structural validity and
    cross-artifact relational invariants** (e.g., `isNotEmpty`, required schema
    keys present, `mergedCount + openCount == totalCount`, or workflow template
    job ID matching the branch-protection check name) rather than hard-coding
    total entry counts (`hasLength(33)`), literal config items, or
    single-constant template substrings (reserve exact count/value equality for
    deterministic unit inputs).
- **Direct Execution & Rendering Verification**: Verify runtime behavior,
  control flow, and UI/CLI output by invoking functions, running CLI commands,
  or rendering components directly. Use raw file-text reads
  (`readAsStringSync()`) specifically for static documentation drift
  (`README.md` `--help` blocks), build/package metadata sync (`BUILD`,
  `pubspec.yaml`), and code-generator input/output fixtures.
- **Perf/Refactor Minimalism vs. Bug-Fix Regression Tests**: Audit existing
  cross-backend and package suites before adding new test files. Keep pure
  perf/refactor tests concise (`~40–80` lines) and scoped strictly to newly
  introduced algorithm or chunking boundaries rather than exhaustive matrices
  for unchanged behavior; bug fixes still require a concise failing-without-fix
  regression test.

<!-- END_SPOT_DEF: dart-test-no-change-detectors -->

- **Base-Class / Shared-Helper Blast Radius**: When modifying a base class,
  mixin, or shared helper, run package-wide `dart analyze` plus subclass/caller
  `rg` across the repository—never restrict verification to `git diff` files.
- **Multi-Platform Web/Wasm Validation (`-p chrome,wasm`)**: Run
  `dart test -p chrome,wasm` whenever a package supports web/wasm or a change
  touches numeric operations, `typed_data`, `js_interop`, or conditional
  imports.
- **Min-SDK Lower-Bound Gating (`Feature.<name>.releaseVersion`)**: Gate tests
  for new language features on `Feature.<name>.releaseVersion`, never raw
  `Platform.version` string matching.
- **Red-on-Base Regression Verification**: For bug fixes and fuzzer regressions,
  run the new regression test against the unpatched base code (via `git stash`
  or before applying the production fix) to verify it actually fails on the
  buggy code path before confirming it passes with the fix.
- **Value Equality (`==` / `hashCode`) Symmetry & Clean Test Descriptions**:
  When implementing or testing custom `==` across subtypes or wrappers (such as
  `SourceSpan` / `FileSpan`), assert symmetric equality (`a == b` and `b == a`),
  `a.hashCode == b.hashCode`, and explicit field values that base `==` may
  ignore. Never embed internal task, ticket, or bookmark IDs in test names.
- **Post-Merge Batch Verification**: After landing multiple or stacked PRs
  (especially touching `CHANGELOG.md` or shared modules), verify every PR
  reached `state == MERGED`, fast-forward local `main`/`master`, and run the
  full `dart test` suite on merged trunk before starting release prep.

## Dart & CLI Design Defaults

- **Zero-Alias CLI Design & Scope**: Never add `package:args` `aliases` or
  speculative CLI flags not requested by the spec; register non-canonical verbs
  in `CommonMistakes` (`FuzzyCommandRunner`) to fail fast with a prescriptive
  hint.
- **CLI Option Descriptor Migration Parity**: When migrating CLI options,
  compare before/after `argParser.options` keys, defaults, and help text for
  parity, and derive boolean getters via `hasOption(descriptor)`.
- **Pattern Matching & Multi-Field Destructuring
  (`dart-use-pattern-matching`)**: Prefer `Uri.tryParse` with object/list
  patterns on `uri.host` and `uri.pathSegments` over multi-group URL regexes,
  and unpack multi-field objects, records, and `MapEntry` loops
  (`final Spec(:a, :b!) = spec;`,
  `for (final MapEntry(:key, :value) in map.entries)`) when extracting `>= 3`
  fields, eliminating a single-use temp, or promoting nullable fields. Details:
  `~/github/skills/skills/dart-use-pattern-matching/SKILL.md`.
- **Resource Lifecycle & Pre-`exit()` Cleanup**: After acquiring an OS resource
  (`HttpServer.bind`, `ServerSocket`, temp directory), wrap any post-bind setup
  in `try` / `catch` (`await server.close(force: true); rethrow;`) or `try` /
  `finally` so setup exceptions never leak open sockets or hang the test runner.
  When tearing down a `StreamController` alongside an upstream
  `StreamSubscription`, chain or await cancellation before closing
  (`subscription.cancel().catchError(controller.addError).whenComplete(controller.close)`).
  Flush and close open file streams (`await sink.flush(); await sink.close();`)
  before calling `dart:io` `exit(code)`, which terminates the VM immediately
  without draining buffered async writes.
- **Analyzer Ignore Scope & Setter/Getter Hygiene**: Use per-line
  `// ignore: <lint>` for `1–3` occurrences in a file so exemptions stay
  auditable at each call site, and `// ignore_for_file: <lint>` when a file has
  `10+` occurrences. Never add `// ignore: avoid_setters_without_getters` when
  removing a getter—convert the orphaned setter to a method or keep/fix the
  getter.
- **Branch-Tail Hoisting & Multi-Line `if` Formatting**: Hoist identical
  trailing side effects (such as `file.writeAsStringSync(...)`) out of `if` /
  `else` branches, cache repeated platform/environment map lookups in local
  `final` variables, and place explanatory comments **above** multi-line
  `if (...)` statements rather than mid-condition where `dart format` unindents
  them.
- **Public OSS Dartdoc & Comment Hygiene**: Omit internal corporate shortlinks
  (`b/`, `cl/`, `go/`) and local task handles (`#XXXX`) from public OSS dartdoc,
  comments, and commit messages—internal links are dead text to external
  readers, and `#XXXX` tokens false-link to unrelated GitHub issues/PRs.
- **Dart Getters**: Prefer `@override String get name => '...';` over
  `@override final String name = '...';`.
- **Dependency Bounds**: Widen upper bounds (`'>=0.5.0 <0.7.0'`) rather than
  bumping `^min`.
- **Package `README.md` Hygiene**: Omit top-level `# <package>` H1 headers
  (redundant with `pub.dev`/GitHub header rendering) and never insert `---`
  horizontal rules; start directly with the introductory description followed by
  `##` sections.
- **Dart & `sem` CLI (`~/github/...`)**:
  - Use `dart_oss` MCP (`lsp` before `grep_search`; `analyze_files` with
    `applyFixes: true` / `dart fix --apply`;
    `read_package_uris`/`rip_grep_packages` for deps; `dtd`/`hot_reload` for
    live apps).
  - Exclusively use `dart install` (`dart install --source path <dir>` or
    `upkeep update dart_install`)—never `dart pub global`.
  - Use `sem entities <file> --only class --only method` before reading files
    `>300 lines`, and `sem entities <dir> --text "<str>"` for AST-scoped string
    search. In `>10k-file` monorepos (`dart-sdk`), restrict `sem` to
    `sem find|callers|refs|grep` or path-scoped `sem entities <subpath>`.

## Shell & Wrapper Scripts (`sh` / `bash`)

- **Canonical Style & `<100`-Line Ceiling**: Follow the
  [Google Shell Style Guide](https://google.github.io/styleguide/shellguide.html)
  (`set -euo pipefail`, `local` separated from `$(...)` to preserve exit codes,
  `readonly` constants, explicit `if` blocks instead of bare `[[ ... ]] && ...`
  under `set -e`, and pure-Bash `${var}` / `[[ =~ ]]` over `echo | sed`
  subshells). Rewrite scripts exceeding `~100 lines` in Dart (`kscripts`) or
  Python.
- **`#!/bin/sh` vs. `#!/usr/bin/env bash` (`BASH_ENV` Fast-Path & macOS Bash
  3.2)**: Hot-path wrappers (`_kscripts_shim`, `grep`, `find`, `du`, `relay-gh`)
  MUST use `#!/bin/sh` so non-interactive subshells with `BASH_ENV=~/.zshenv` do
  not re-source `~/.zshenv` on every call. Keep `~/.zshenv`
  POSIX/`bash`-compatible (guard any Zsh-only syntax with
  `[ -n "${ZSH_VERSION:-}" ]`). Avoid Bash 4+ builtins (`mapfile`, `readarray`,
  `declare -A`, `${var,,}`) in scripts or Git hooks that can run under macOS
  `/bin/bash` 3.2; use `while IFS= read -r` loops instead.
- **Zero-Alias Prescriptive CLI Wrappers**: Never silently rewrite or alias
  unsupported CLI flags in `~/.local/bin/*` wrappers—fail fast (`exit 64`) with
  a concise prescriptive hint teaching the canonical invocation. Scan leading
  flags up to the first non-flag token (and stop option scanning at `--`) rather
  than inspecting only `${1:-}`.
- **Verification (`shellcheck` + Failing Edge-Case Probe)**: Run
  `shellcheck <script>` (zero warnings/errors) and execute at least 2 safe,
  failing/adversarial flag combinations (`--flag=val`, `--flag val`, `-fval`,
  `--`) before committing.
