# Security Policy

## Supported versions

Only the [latest release](https://github.com/naufaljct48/senritsu/releases/latest) gets security fixes. Update before reporting.

## Reporting a vulnerability

Use GitHub private vulnerability reporting: open the repository's **Security** tab and choose **Report a vulnerability**, or go straight to the [new advisory form](https://github.com/naufaljct48/senritsu/security/advisories/new).

Do not open a public issue, pull request or discussion for a vulnerability.

Include the app version, platform and OS version, steps to reproduce, and what an attacker gains.

## What counts

Examples of what is in scope:

- Leaking the YouTube Music cookie, the Spotify `sp_dc` cookie or access tokens that the app stores on the device after sign-in: through logs, the diagnostic log, crash output, other apps or the network.
- The local stream proxy (`lib/data/services/local_stream_proxy.dart`) being reachable from other hosts, or being usable by another app on the device to read files or make requests it should not.
- Code execution, file writes outside the app's storage, or a crash that can be triggered remotely through crafted metadata, playlist links, lyrics or stream responses.
- The update check being tricked into pointing you at a download that is not an official release from this repository.

## What does not count

- YouTube or Spotify changing their private APIs so that search, sign-in or playback breaks. That is a bug: use the bug report form.
- Problems that need an already compromised or rooted/jailbroken device, or physical access to an unlocked one.
- Issues in YouTube, Spotify, LRCLIB or other third-party services themselves. Report those to the service.
- Whether using the app is allowed by those services' terms. See the [disclaimer](README.md#disclaimer) in the README.

## What to expect

Senritsu is maintained by one person. Reports are handled on a best-effort basis: you will get a reply when the report has been read, and a fix will ship in a new release when one is needed. There is no bug bounty.
