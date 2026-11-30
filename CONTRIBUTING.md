# Contributing to RUWAC iOS

Start each independent contribution from the current upstream main. Preserve
unpublished work in its existing checkout. Check open pull requests before
starting and again before publication.

Use XcodeGen with project.yml and the committed package lock. Run the RUWAC
scheme's unit and UI targets on both iPhone and iPad for native changes.
The loopback fixture setup is documented in docs/PORT-NOTES.md. Confirm that
required tests executed on each device. Record the test counts, failures,
skips and simulator identities. Keep fixture manifests and credentials private.

Run the portable contract check from the checkout root:

```sh
python3 ops/check_engineering.py
python3 -m unittest discover -s tests -p test_engineering.py
git diff --check
```

Open a focused PR against main, using a contribution branch or fork. Include
the exact upstream commit, feature IDs, implementation, tests executed,
environments still unverified, PR dependencies and integration considerations.
Use a draft PR for native changes awaiting qualification. The integration
maintainer owns merging, version allocation, signing and distribution.
