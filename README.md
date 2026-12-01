# Flutter Dependency Matrix

[![Pub.dev version](https://img.shields.io/pub/v/flutter_dep_matrix.svg)](https://pub.dev/packages/flutter_dep_matrix)
[![License: BSD 3-Clause](https://img.shields.io/badge/license-BSD--3--Clause-blue.svg)](LICENSE)

**Find out which Flutter SDK a dependency change breaks before you merge it.**

`flutter_dep_matrix` runs Flutter's Pub solver on two Git commits. For each SDK, it shows whether the candidate still resolves, introduces a conflict, or fixes an existing one. Use it to review dependency updates, verify a committed lockfile, or check a Flutter SDK migration in CI.

[Quick start](#quick-start) · [Example output](#example-output) · [GitHub Actions](#github-actions) · [Troubleshooting](#troubleshooting)

## Quick start

You'll need **Dart 3.8+**, Git, and an installed Flutter SDK. Run these commands from the root of a Flutter app with both commits available locally.

```sh
dart pub global activate flutter_dep_matrix

dart pub global run flutter_dep_matrix compare \
  --base origin/main \
  --sdk "$(command -v flutter)"
```

The candidate defaults to `HEAD`. To check an upgrade alongside your current SDK, repeat `--sdk` with the path to the second Flutter executable. For a pull request, pass the PR's base commit to `--base`.

To write reports for CI or review, add `--json build/compat.json --markdown build/compat.md`. The CLI creates missing output directories. Use distinct destinations for the two formats.

## Example output

In the included demo, a candidate requires `collection 1.18.0`. On Flutter 3.41.9, `flutter_test` pins `collection` to `1.19.1`. The baseline resolves and the candidate fails, so the CLI reports a regression and shows the conflicting constraints.

```text
SDK 1: Flutter 3.41.9 / Dart 3.11.5 · regression
  resolved → conflict
  Candidate: Because every version of flutter_test from sdk depends on collection 1.19.1 and checkout_demo depends on collection 1.18.0, flutter_test from sdk is forbidden.
    | So, because checkout_demo depends on flutter_test from sdk, version solving failed.
```

After the candidate accepts the SDK pin, the same comparison reports `resolved → resolved` and exits with `0`.

See the [example walkthrough](https://github.com/DevWahabBaloch/flutter_dep_matrix/tree/main/example) for the complete comparison. To replay both runs from a clone of this repository, run `dart pub get` and `dart run example/demo.dart`. In VS Code, select **Tasks: Run Task → Dependency Matrix: run Flutter demo**. The demo creates a temporary Git repository and writes both runs to `build/demo/`. Pass Flutter executable paths to the demo if it can't find your SDK.

## Resolution modes

| Mode | What Pub checks | Use it for |
| --- | --- | --- |
| `fresh` (default) | Resolves each commit from scratch with the selected SDK. | Dependency changes and SDK upgrades. |
| `locked` | Verifies each commit's `pubspec.lock` using `--enforce-lockfile`. | CI checks for apps that commit their lockfile. |

Fresh results can change as registry contents or caches change. Locked mode requires a committed lockfile on both refs.

| Exit code | Meaning |
| --- | --- |
| `0` | The candidate resolves on every SDK, including any SDK where the baseline failed. |
| `1` | At least one SDK has a confirmed regression. See the individual rows for any incomplete checks. |
| `2` | The comparison found an existing failure, an incomplete check, or a CLI or report error. |
| `130` / `143` | The comparison was interrupted by SIGINT or SIGTERM. |

Run `dart pub global run flutter_dep_matrix --help` for all options. Use `--repo` to point to another Git root and `--timeout` to change the 120-second limit per Flutter command.

## GitHub Actions

This pull-request workflow checks two pinned Flutter SDKs in separate jobs and shows each report in the job summary. Replace the SDK versions with releases your app supports. It assumes the Flutter app lives at the Git root.

```yaml
name: Flutter dependency compatibility

on: pull_request

permissions:
  contents: read

jobs:
  dependency-check:
    runs-on: macos-latest
    strategy:
      fail-fast: false
      matrix:
        flutter: ['3.41.8', '3.41.9']

    steps:
      - uses: actions/checkout@v6
        with:
          fetch-depth: 0
          persist-credentials: false
          ref: ${{ github.event.pull_request.head.sha }}

      - uses: subosito/flutter-action@v2
        with:
          flutter-version: ${{ matrix.flutter }}
          channel: stable
          cache: true

      - name: Compare dependency resolution
        env:
          BASE_SHA: ${{ github.event.pull_request.base.sha }}
        run: |
          dart pub global activate flutter_dep_matrix 0.1.2
          dart pub global run flutter_dep_matrix compare \
            --base "$BASE_SHA" \
            --candidate HEAD \
            --sdk "$(command -v flutter)" \
            --markdown build/compat.md

      - name: Show compatibility report
        if: always()
        run: |
          if [ -f build/compat.md ]; then
            cat build/compat.md >> "$GITHUB_STEP_SUMMARY"
          fi
```

For custom CI, use the versioned JSON report. It includes the commit SHAs, SDK revisions, both resolution outcomes, lockfile hashes and resolved package versions on successful checks.

## Supported scope

- **Hosts:** macOS verified. Linux is a supported target awaiting end-to-end verification.
- **Projects:** One Flutter app at the Git root, with standard Pub.dev and Flutter SDK dependencies. Pub workspaces, dependency overrides, explicit hosted endpoints, Git and path dependencies, tracked symlinks, and tracked generated Pub metadata are outside the current scope.
- **Isolation:** The CLI resolves complete commits in temporary Git worktrees, including files excluded by a sparse checkout. Git metadata and SDK or Pub caches can change. Run it with repositories and SDKs you trust.
- **Compatibility:** A passing report confirms Pub resolution for the selected SDKs. Native builds and runtime behavior require their own checks. The CLI and JSON report are the supported interfaces.

## Troubleshooting

| What you see | What to check |
| --- | --- |
| Git ref could not be resolved | Fetch the base and candidate commits. If you use a shallow CI checkout, give it enough history to include both. |
| SDK could not be identified | Pass the installed Flutter executable, such as `/path/to/flutter/bin/flutter`, to `--sdk`. |
| Locked check fails | Verify that both commits contain `pubspec.lock`. An outdated lockfile can require regenerating it with the target SDK. |
| Result is indeterminate | Check the diagnostic for a missing SDK, unsupported input, network failure, or timeout. Rerun the reported Pub command in a disposable checkout for more detail. |
| A worktree remains after a forced kill | Run `git worktree list` and remove only the temporary worktree created by the interrupted run. |

## Contributing

Share bugs and feature requests in [GitHub Issues](https://github.com/DevWahabBaloch/flutter_dep_matrix/issues). For a resolution issue, include your Flutter version, mode, and a sanitized report or minimal reproduction.

```sh
dart pub get
dart format --output=none --set-exit-if-changed bin lib test example
dart analyze
MATRIX_TEST_FLUTTER="$(command -v flutter)" dart test
```

The tests use temporary Git repositories and controlled SDK fixtures. Setting `MATRIX_TEST_FLUTTER` also runs the locked-mode test with a real Flutter SDK.
