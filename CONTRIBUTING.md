# Contributing

Bug reports and pull requests are welcome. For a larger change, such as a new rule, a new mode or a redesign, open an issue first so we can agree on it before you build it.

## Making a change

1. Fork the repository and branch off `main`.
2. Build and test as described in [Build and run](README.md#build-and-run). Changes to the rules in `Sources/SpectraCore` need a test in `Tests/SpectraCoreTests`.
3. Open a pull request against `main`. CI runs the rules tests and builds the app for macOS and the iOS Simulator; it has to pass before merge.

Pull requests are squash-merged, so the PR title becomes the commit message: write it as a short summary of the change.

By contributing you agree that your work is released under the [MIT License](LICENSE).
