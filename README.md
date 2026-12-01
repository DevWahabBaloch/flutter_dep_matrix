# Flutter Dependency Matrix

See which Flutter SDK a dependency change breaks before it reaches your team.

`flutter_dep_matrix` runs Flutter's own Pub solver on two Git commits. It reports which SDKs still resolve, which developed a new conflict, and which checks could not finish. It includes Pub's evidence for recognized failures.

## Run the demo in VS Code

Open this package folder and run **Tasks → Run Task → Dependency Matrix: run Flutter demo**. You can also run the same command in a terminal.

```sh
dart pub get
dart run example/demo.dart
```

The demo creates a disposable Git repository, shows the solver rejecting a conflicting `collection` constraint, and checks the same project after the fix. The CLI should return `1` for the first comparison and `0` for the second. The demo task succeeds when both outcomes match. It writes JSON and Markdown summaries under `build/demo/`. Pass one or more Flutter executable paths to the demo if automatic SDK discovery is unsuitable.

## Check your app

Requirements are Git, Dart 3.8 or newer, and an already initialized Flutter SDK. Install the CLI with Pub. Reports are written relative to the directory running the command, unless you supply absolute paths.

```sh
dart pub global activate flutter_dep_matrix

flutter_dep_matrix compare \
  --repo /path/to/flutter-app \
  --base origin/main --candidate HEAD \
  --sdk /path/to/current/flutter/bin/flutter \
  --sdk /path/to/upgrade/flutter/bin/flutter \
  --mode fresh \
  --json build/compat.json \
  --markdown build/compat.md
```

Use one `--sdk` per installed executable, up to eight. Fetch both refs before running in a shallow CI checkout. Use `--timeout` to change the 120-second limit for each Flutter command.

- **Fresh** removes the lockfile in each temporary checkout and lets Pub resolve again. The registry and cached artifacts can change between runs.
- **Locked** requires a committed `pubspec.lock` on both refs and passes `--enforce-lockfile` to Pub.
- **Exit 0** means the candidate resolved on every SDK, including any SDK where the baseline was blocked.
- **Exit 1** means there was a confirmed regression on at least one SDK. Other rows can still be indeterminate.
- **Exit 2** means an existing failure, an incomplete result, or a CLI or reporting error.
- **Exit 130 or 143** means the CLI stopped on SIGINT or SIGTERM after cleaning up its active worktree.

## Supported scope

This release targets macOS and Linux and checks dependency resolution for one Flutter app at the Git repository root. macOS is verified. Use public Pub.dev dependencies and Flutter SDK dependencies. Workspaces, dependency overrides, explicit hosted endpoints, path or Git dependencies, and tracked symlinks or generated Pub metadata produce unsupported outcomes. Native builds and runtime compatibility require separate tests. The CLI and versioned JSON report are the supported interfaces. Dart files under `lib/src` are internal.

The CLI compares complete committed snapshots, including files omitted by a sparse checkout. It creates and removes temporary Git worktrees and writes to report paths you explicitly supply. JSON and Markdown need distinct destinations. If a hard kill prevents cleanup, use `git worktree list` and remove only the temporary worktree associated with the interrupted run. Git metadata and the SDK or Pub caches can still change. Run the tool in trusted repositories with SDKs you trust. JSON includes commit SHAs, SDK revisions, outcomes, lockfile digests and resolved package versions. Infra errors and unknown solver output remain indeterminate.

## Verify locally

```sh
dart format --output=none --set-exit-if-changed bin lib test example
dart analyze
MATRIX_TEST_FLUTTER="$(command -v flutter)" dart test
```

The default tests use Git worktrees and controlled SDK fixtures. Setting `MATRIX_TEST_FLUTTER` also runs the locked-mode integration test with a real Flutter executable. Run the demo to verify fresh resolution and view the reports.
