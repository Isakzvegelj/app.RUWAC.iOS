# RUWAC iOS engineering

Read CONTRIBUTING.md and engineering/requirements.md before changing the client.
Use the committed Package.resolved with the XcodeGen project. Keep the existing
iPhone and iPad targets, bundle identity and release numbers.

Preserve saved-host trust, daemon-owned processes and the distinction between
reading output and mutating a terminal. Every contribution that changes these
boundaries needs a regression test. Update the local feature register when a
covered behavior or its acceptance test changes.

Submit changes to qualification scripts, workflows and engineering requirements
separately from application features. Preserve failing results and identify the
environment for each executed check.
