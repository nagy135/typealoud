# TypeAloud

- Finish every requested app change by running `make test` and then `make install` from this checkout. For Parakeet changes, run `TEST_PARAKEET=1 make test` instead of the default test run.
- Verify that the installed executable in `~/Applications/TypeAloud.app` matches the new build and that the installed bundle passes `codesign --verify --strict`. Fix failures before handing back whenever possible. Report any blocker and whether the change is installed.
- Preserve the existing signing identity and macOS permissions. Do not bypass the update check.
