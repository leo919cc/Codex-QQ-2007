---
name: codex-qq-2007-macos
description: Install, personalize, launch, verify, repair, update, or restore the Codex QQ2007 deep-replica skin on macOS while preserving native Codex behavior.
compatibility: macOS, official Codex Desktop app, signed bundled Node.js 20 or newer
---

# Codex QQ 2007 for macOS

This file is an optional Codex capability entry. The delivery is a complete standalone project; users do not need to install it as a Skill.

## Workflow

1. Run `Install Codex Dream Skin.command` from the complete `macos/` folder.
2. Switch to `preset-codex-1907-deep` and start the installed engine.
3. Use the toolbar skin button to switch between the deep replica and original Codex.
4. Verify the live result with `Verify Codex Dream Skin.command`.
5. Restore only the official appearance with `Restore Codex Dream Skin.command`; this intentionally keeps the tool, SwiftBar plugin, marker launchers, and private themes.
6. Fully uninstall only when explicitly requested by running the installed `scripts/restore-dream-skin-macos.sh --uninstall --restart-codex`; this restores the prior SwiftBar plugin directory and removes only project-owned install/state paths and marked launchers.

## Guardrails

- Never modify the official `.app`, `app.asar`, or its code signature.
- Use the official Codex app's signed Node.js runtime only after validating its signature, Team ID, architecture, and minimum version.
- Launch the verified official Codex executable with a parent-child CDP pipe; never open a TCP debugging port or provide a socket fallback.
- Keep the pipe owned by the controller for the full themed session and reject non-Codex renderer targets.
- Preserve all native cards, navigation, project selectors, task content, composer controls, and keyboard focus.
- Preserve native project, task, message, Diff, approval, reasoning, tool-call, and composer structures.
- Keep decoration at `pointer-events: none`.
- Require explicit authorization before restarting an already-running Codex instance.
- Stop a controller only when its recorded PID, executable, command line, instance token, and start time all match.
- Never persist renderer titles, routes, conversation text, project names, profile text, or visual captures as verification evidence.
- Treat `--uninstall` as distinct from appearance restore; never imply that the appearance-only command removes private themes or persistent menu components.

## Key resources

- `../README.md`: repository overview and installation guide.
- `../docs/CODEX-1907.md`: skin switching and personalization guide.
- `scripts/pipe-controller.mjs`: private pipe ownership, official app launch, lifecycle, and privacy-safe state.
- `scripts/cdp-pipe.mjs`: bounded NUL-framed DevTools protocol transport.
- `scripts/injector.mjs`: payload construction, managed injection, removal, and privacy-safe verification.
- `assets/dream-skin.css`: live native interface styling.
- `assets/renderer-inject.js`: idempotent DOM integration and cleanup.
- `scripts/doctor-macos.sh`: signed-runtime, payload, and optional live-session self-check.
