# Sending an update

1. Change the code, then run `bash scripts/qa/verify-tests.sh all`. Close other Xcode test runs first: macOS has one test service, and a second run waits forever.
2. Run `bash scripts/release.sh 1.2.1 15 "What changed"`. Raise both numbers every time. The second one decides what counts as newer.
3. Upload the `.dmg` and the source `.tar.gz` from `dist/` to a GitHub release named `v1.2.1`.
4. Put `dist/appcast.xml` on the feed page. Friends see the update within a day.

Keep safe: the signing key is in the login keychain as `homewide`. Without it no installed copy accepts another update.
Keep signing with the same certificate, "Homewide Signing". It holds no name or email. A different one makes macOS ask for all permissions again.
If it is not in the login keychain, set `KEYCHAIN` to the keychain file that holds it.
Set `PRIVATE` to a file with words that must never be shared, one per line. The script stops if it finds one in the app, the source or the feed.
The public repository gets the contents of the source `.tar.gz`, never this whole folder.
The feed address and public key are in `FineTune/Info.plist`.

## Reading a problem report

1. Unzip it and open `summary.txt`: what went wrong, the app version, macOS and the Mac model are at the top.
2. In `Homewide.log`, look for `ERROR`, `WARNING` and `Sound gap` around the time in the report.
3. For a crash (`Homewide-….ips`), use the `-symbols.zip` of the same version from `dist/`. Keep that file for every version you share and never publish it.
