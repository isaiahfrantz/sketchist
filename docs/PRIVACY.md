# Privacy Policy — Sketchist

**Effective date:** 2026-12-31
**Publisher:** Isaiah Frantz (the "Sketchist" developer)

## We collect nothing

Sketchist is an offline-first drawing application. It **does not collect,
transmit, sell, or share any personal information**. There are no accounts,
no usage analytics, no telemetry, no crash reporting to the developer, no
advertising, and no tracking technologies of any kind. Because nothing is
collected, there is nothing to opt in to or out of — your privacy setting is
"nothing leaves your device," permanently and by default.

## Where your drawings live

Your books are stored **on your own device**, inside the app's private
sandbox (plus a storage folder you may choose, e.g. your iOS *Documents*
folder so files appear in Files/Finder). Deleting the app deletes that data.

## Sync — only if *you* connect *your own* storage

Sketchist runs **no servers**. If you explicitly enable remote backup/sync,
your books travel directly between your device and the storage service **you**
chose (a WebDAV/SFTP server you operate, or your own Google Drive account):

- **Your files, your account, their terms.** Once synced, the storage
  provider's own privacy policy governs the copies stored in *your* account.
  Sketchist never sees or holds a copy en route.
- **Google Drive (optional):** Sketchist uses Google's standard OAuth 2.0
  sign-in so that *you* grant it access — with the narrow `drive.file` scope,
  meaning Sketchist can read/write only the files it created inside your own
  Drive. Google processes the sign-in according to the
  [Google Privacy Policy](https://policies.google.com/privacy); Sketchist
  receives only the access/refresh tokens for that grant.
- **Credentials stay on your device.** Server addresses and OAuth tokens are
  stored locally in the app's sandbox with restrictive permissions. Removing a
  provider inside the app revokes Drive access and deletes the stored tokens.
  Nothing is ever sent to the developer.

## Children

Because no personal information is collected by the app, Sketchist is
appropriate for users of all ages.

## Changes

If this policy ever changes, the new version will be posted here with a new
effective date, alongside the app's public repository:
<https://github.com/isaiahfrantz/sketchist>.

## Contact

Open an issue at <https://github.com/isaiahfrantz/sketchist/issues>.
