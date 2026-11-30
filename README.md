# app.RUWAC.iOS

Native SwiftUI development candidate for iPhone and iPad, targeting iOS 17 or later.
Use **Add Host** to save SSH connection details or **Import JSON** to open a
`ruwac.hosts.v1` file from Files and review the changes before saving.
Select a saved host with an SSH username and choose **Discover Sessions**.
Confirm a first-use fingerprint against a trusted source. For key login, use
**Show Phone SSH Key** and enroll the displayed public key on the SSH account.
Discovery lists sessions from the existing daemon selected by the saved socket.
Select a session to see its windows and their running or ended panes. Password
hosts prompt once per inventory load. Select a pane to view its output. Running
panes refresh every two seconds while the app is active. Ended panes show saved
output. On a verified running process, review a draft and confirm **Paste and
Send Enter**, or send a key from **Keys** with confirmation. **Reconnect** keeps the draft and
requires the same pane and process before restoring input.

Open **Saved Threads** on a verified host or **Threads** from a terminal.
Choose Codex or Claude, search saved names and folders, and confirm the exact
thread before resuming. RUWAC opens or reuses a separate terminal for that
thread. Closing it returns to the original terminal and its draft.

Open **Workbench → Workshop → Pane 1** to see a read-only color snapshot.
Use **Terminal options** to turn colors off or **Fullscreen terminal** to expand
the output. **Archived session** contains saved output. **Empty host** and
**Unavailable host** exercise empty and retry states. The demo hosts use bundled data.

The `RUWAC` XcodeGen scheme includes protocol and navigation tests. Use the shared
`0rig ios` workflow from the editable source at `/zDev/app.RUWAC.iOS`, with
project generation and testing in the provisioned checkout at `/app/RUWAC.iOS`.

See [port notes](docs/PORT-NOTES.md) for reference versions, protocol behavior,
parity gaps, and release requirements.

For parallel work, start a branch from `main` and open a pull request. The
integration maintainer reviews and merges changes into `main`.

`app.RUWAC` is the Android mobile client and `app.RUWAC.iOS` is the native iPhone
and iPad client. Desktop `RUWAC` owns the Linux daemon and GTK UI. The native
Mac client is a separate project at `/zDev/RUWAC.mOS`. Both native clients use
the daemon protocol and have independent build and release tracks.
