# Native client requirements

## Protocol and lifecycle

A saved bookmark identifies the SSH endpoint, account, pinned host key,
executable and socket. Verify trust before offering an authentication method.
Keep credentials out of exports, logs and test evidence. Review and persist
host catalog changes atomically.

The SwiftUI hierarchy selects a saved host, session, window and pane. The
protocol client correlates request and reply IDs, bounds reply sizes and
validates returned identities. The SSH transport carries protocol data through
standard input. Keep draft text out of command strings and process arguments.

The remote daemon owns PTY size, lifetime and process identity. Closing a
view, switching hosts, rotating or suspending the app must preserve the PTY.
Cancel local work and discard obsolete responses. Keep ended panes read-only.
Require current target and foreground verification before sending input.
Preserve unacknowledged drafts and require review after uncertain delivery.

## Evidence and compatibility

The machine-readable feature register maps stable behavior IDs to named
regression tests. The portable check verifies those references. Functional
evidence comes from executing the tests. A simulator receipt identifies its
source commit, lockfile, device family and executed cases. Label synthetic SSH
and disposable real-daemon tests separately. Physical-device and live-provider
claims need evidence from those environments.

The client baseline for this register is a9c4e4575a7db19d6b3b89f850d11d8fe23a92bf
(bundle com.pzb.ruwac.ios). RUWAC v0.4.96 at
6cfc8982038e10002559f578d12844053ed710b1 is the Linux protocol reference.
RUWAC.mOS at 4f4792c3d7f50dcee8a62799121cddbe23d3c195 supplies the engineering
precedent. Android v0.2.14 is the reported behavior reference pending independent
source verification. These revisions identify references, not cross-platform
qualification results.
