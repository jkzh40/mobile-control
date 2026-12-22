# AGENTS

## Context

- A tool for agents and people: it drives iOS apps on devices and simulators
  from the Mac. Exposure is local: it signs with the user's team and controls
  their devices.
- Greenfield. The plan format, the CLI and the MCP tools have no outside
  consumers to keep compatible. Change the plan format with its `version`,
  `docs/plans.md` and `Examples/` together.

## Layout and ownership

- `README.md` § Layout lists the targets. Shared types live in
  `MobileControlKit`, which imports only Foundation, so the runner can use it.
  Behaviour on the Mac lives in `MobileControlCore`. `MobileControlCLI` parses
  arguments and MCP messages and calls Core.
- The runner (`iOS/MobileControlRunner`) owns everything that calls XCTest.
  Private XCTest calls stay in `EventSynthesis.m`, and `docs/internals.md`
  lists them.
- `ScreenCapture` in the runner is the one way to capture the screen, for
  screenshots, frames and recordings. Captures hold the panel's pixels and
  their orientation. On the Mac, screen pixels are read through
  `ScreenImage.upright`, so every pixel coordinate is in the upright image.
  The runner's screen size and scale come from `ScreenCapture.measure`, not
  `UIScreen`, which Xcode's runner app gets letterboxed on some iPads.
- `StandIns/<name>/` owns the libraries that go into a simulator app under
  test. Core owns their controllers and the launch that adds them,
  `StandInLibraries`. The runner and the host app never link them. See
  `docs/stand-ins.md`.
- `project.yml` is the source of `MobileControl.xcodeproj`. Regenerate and
  commit the project together.

## Checks

- `bin/check` runs the tool rules: swift-format (`.swift-format`), the Swift
  tests, the project against `project.yml`, an unsigned runner build for
  devices and the Simulator, `StandIns/build`, `Examples/apps/build` and
  `conformance.py` against `peripherals.py`, the Bluetooth host.
- Review rules: a change to the runner or the session path is checked with a
  plan on a device, and the summary says which device and Xcode.
- Scripts: `#!/bin/sh` with `set -eu`, a header with what the script does,
  `Usage:` and `Exits:`. A script that needs what `sh` lacks, such as an
  HTTP server, is Python with the same header.
- Check the change on the physical iPad Pro (UDID 00008112-001164281A78A01E)
  This serves as the live verfication.
- Tests are only added if they provide value and validate logic. 
- Comments are only added if they express intent, do not restate the code.

## Notes

- One issue per pull request against jeppesen-foreflight/mobile-control
  `main`, with Closes #N in its body. Name the device and Xcode in the commit
  message and the pull request when you checked on the device. Never push to
  `main`.
- Push branches to the `jepp` remote and open pull requests there as
  `jack-zhao_jepp`. `jkzh40` cannot see that repository.
- Stop sessions when done with implementation `mobile-control session stop`
