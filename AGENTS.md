# AGENTS.md: jarvis-watt

Install for a person: `brew install mertegemencaliskan/jarvis/jarvis-watt`, then `jarvis-watt doctor`, then `brew services start jarvis-watt` if they want the menu-bar app.

Layout: `Sources/PowerCore` sensors and maths, no UI and no app imports (other apps may copy it as it is); `Sources/Shared` server probes; `Sources/CLI` command and bench; `Sources/App` menu bar.

Rules
- `scripts/test.sh` must pass before every commit.
- Never show 0 for a missing sensor. Never write invented or example numbers into Results.
- No dependencies, no `sudo`, never change a power setting.
- Reports must not contain user names, host names, serial numbers or local paths.
- Before `bench`: nothing else may use the model, including you.
