# SwiftLint Setup for Moonforge

## Run the project check

The verified CLI version is SwiftLint 0.65.1. Install SwiftLint with Homebrew if needed.

```bash
brew install swiftlint
```

From the repository root, check the installed version and run the same strict check used for local verification.

```bash
swiftlint version
swiftlint lint --strict --no-cache
```

Strict mode treats warnings as failures. The command leaves source files unchanged. To inspect one file during development, run the following command and then run the full check before reporting project-wide results.

```bash
swiftlint lint --strict --no-cache Moonforge/MetalEngine/Rendering/SceneRenderer.swift
```

## Configuration

[.swiftlint.yml](.swiftlint.yml) defines the included directories, exclusions, thresholds and rule lists. The full check includes Moonforge and MoonforgeTests. Output uses the Xcode reporter.

- The line length thresholds are 150 characters for a warning and 200 for an error. Comments and URLs are exempt.
- The disabled rules are todo, force_try, force_cast and implicitly_unwrapped_optional.
- The opt-in list includes empty_count, first_where and weak_delegate. The project does not opt into force_unwrapping.
- The custom no_print_in_production rule checks lines that start with print after optional whitespace. Test paths are excluded from this custom rule.

Use `swiftlint rules` to inspect the installed rules. If results differ between machines, compare the CLI versions, working directories and configuration files first.

## Xcode and automation

The Moonforge target has no SwiftLint shell script phase or SwiftLint package plugin. Building or testing the app does not run the lint check. Use the manual command above. It requires no changes to Xcode preferences, signing or user script sandboxing.

For a separate automation job, run the same strict command from the checkout root and propagate its exit status. Keep lint failures separate from compiler diagnostics and test failures.
