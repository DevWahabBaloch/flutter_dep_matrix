# Compare Flutter dependency resolution

Compare two Git commits to see whether a dependency change breaks Pub resolution on a Flutter SDK your app supports.

## Check a Flutter app

Install the CLI, then run the comparison from the Git root of a Flutter app. This example compares your current commit with `origin/main`. Both commits must be available locally.

```sh
dart pub global activate flutter_dep_matrix

dart pub global run flutter_dep_matrix compare \
  --base origin/main \
  --candidate HEAD \
  --sdk "$(command -v flutter)" \
  --json build/compat.json \
  --markdown build/compat.md
```

Repeat `--sdk` with the path to a second installed Flutter executable to check an upgrade alongside your current SDK. Add `--mode locked` to verify both commits' existing lockfiles.

## Reproduce a regression

From a clone of the [package repository](https://github.com/DevWahabBaloch/flutter_dep_matrix), run the bundled demo.

```sh
dart pub get
dart run example/demo.dart
```

The demo creates a disposable Flutter fixture. On Flutter 3.41.9, the candidate's `collection 1.18.0` constraint conflicts with the `1.19.1` pin from `flutter_test`. The first comparison reports `resolved → conflict` and returns exit code `1`. The second comparison accepts the SDK pin, reports `resolved → resolved`, and returns `0`.

Open `build/demo/broken.md` and `build/demo/fixed.md` to compare the reports. JSON versions are in the same directory.
