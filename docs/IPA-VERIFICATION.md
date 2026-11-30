## IPA release handoff

Use the owner's approved 0rig allocation from the Android mobile core with an
iOS slot of 2, 4, 6 or 8. Record the tag and exact commit. The tag projects to
the numeric Apple marketing version. The app keeps its registered bundle ID
`com.pzb.ruwac.ios` and increments the build independently of the slot.

Check the approved local tag and its public GitHub identity before exporting an
archive. An unpublished approved tag is accepted. A public tag must point to
the same commit.

```sh
python3 -B ops/verify-ipa.py --source-only --tag "$APPROVED_TAG" \
  --source-commit "$APPROVED_COMMIT" --previous-build "$PREVIOUS_BUILD"
```

On an authorized Apple runner, keep the simulator results for iPhone and iPad
with their Xcode versions, result bundles and source receipt. Export a signed
device IPA from the reviewed archive. Use Xcode's local export destination and
keep the reviewed version and build numbers when exporting. Record the highest
previous App Store Connect build used for the allocation, then run:

```sh
python3 -B ops/verify-ipa.py "$IPA" --tag "$APPROVED_TAG" \
  --source-commit "$APPROVED_COMMIT" --previous-build "$PREVIOUS_BUILD" \
  --team-id "$APPROVED_APPLE_TEAM" > "$IPA_RECEIPT"
```

Signed verification repeats the public Git tag check. It verifies the tag projection, IPA metadata and hash, device
executable slices and their deployment targets and SDK versions, Apple distribution signature, embedded profile,
application identifier, signer certificate and expiration. The receipt pairs
the IPA with its declared tagged source and dependency lock. Keep the archive
build log as the provenance for that pairing. `--metadata-only` supports
fixture checks on Linux and marks signing as unchecked.

TestFlight is a distinct upload and processing run on the authorized Apple
account. Keep the processed build ID and status, tester installation on iPhone
and iPad, distribution group, and export-compliance result with the signed IPA
receipt. Obtain upload approval separately from candidate review. The local
verifier uses no App Store Connect credential and performs no upload.

- [App Store Connect upload requirements](https://developer.apple.com/news/upcoming-requirements/)
- [Apple distribution and TestFlight workflow](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases)
- [Provisioning profile structure](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)
