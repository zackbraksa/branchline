# Branchline

Branchline is a macOS Git client. Keep tests for repository and sync operations on disposable local repos and remotes.

## Build and verify

- Use Xcode 26 or later, Python 3, and Git. Run `./script/build.sh` and open `dist/Branchline.app` for UI verification.
- Use `swift test --disable-sandbox` and `python3 -B -m unittest discover -s script/tests -v` for affected logic and scripts.

## App icons

Use the [app-icon-design skill](.agents/skills/app-icon-design/SKILL.md) for app icon work.

## Native design skills

Load the local guide that matches the UI work.

- [`$macos-command-design`](.agents/skills/macos-command-design/SKILL.md)
- [`$macos-settings-design`](.agents/skills/macos-settings-design/SKILL.md)
- [`$macos-workspace-design`](.agents/skills/macos-workspace-design/SKILL.md)
