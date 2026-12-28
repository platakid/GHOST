# GHSTX 0.5.4 beta — validation
This source archive replaces the existing root files. It is not a signed IPA.
The pinned upstream engine, map UI, saved places, GPX handling, route playback
and existing simulator QA are retained. GHSTX.conf is obsolete and may be
removed from the repository; it is no longer downloaded, linked, or bundled.

## Validation performed in this workspace
- Python build-patch syntax checked.
- Patch anchors checked against a partial fixture retrieved at the pinned upstream commit.
  The production fingerprint check is unchanged; full upstream archive was not built here.
- Codemagic YAML, profile YAML, bundle version and archive validated.
- No Swift compiler/Xcode/iPhone available. Native compilation and mobile GPS behavior are unverified.

## Codemagic
Upload the root files into a test branch of your repository, replacing matching
files. Run the existing ghstx-ios workflow. Review the simulator QA, device
build log, and generated GHSTX-0.5.4-unsigned.ipa. Sign with your usual trusted
method. Keep private signing data and pairing files out of the repo.

## Physical-device checks (your own test phone)
1. Import the GHSTX profile into Clash Mi; enable it. Import your valid pairing
   file in GHSTX and allow development files to download with Internet.
2. Turn Wi-Fi off in Settings, leave cellular on, select a point, then use
   Menu > Données mobiles > Démarrer. Turn off cellular only and return to GHSTX.
   Expected: GHSTX detects the unavailable routes and sends the point once.
3. When asked, turn cellular on, return to GHSTX. Expected: the open session
   responds; check the position in Apple Maps and confirm Internet works.
4. Repeat with another point; check the route/favorites UI still works.
5. Try missing pairing/profile, interrupted network, slow connection and disabled
   developer mode. Expected: simple recovery steps, no unsupported success claim.
6. Restore real GPS before disconnecting the VPN, and verify in Maps.

The local-address profile contains no remote proxy or account credentials.
Network indicators report observed route availability, not the radio switch itself.
No claim of compatibility with every iOS release is made.

## 0.5.4 hotfix — reported "Commande indisponible"
The 0.5.3 screen could complete a request as failed immediately after posting a
SwiftUI notification, before the engine had acknowledged it. The new command
is delivered for at most eight seconds before acceptance. Once claimed, it is
never delivered again. A completion is single-shot, and a finished request
cannot be accepted later. Missing pairing, busy engine, invalid coordinate, no
internal acknowledgement, and native command failure now have distinct results.
The manual setup retry uses Wi-Fi only; on cellular use the mobile guide. Beta
diagnostics are enabled in engine Settings > Logs. Never share pairing files
or signing information; share only relevant error lines.

The original 0.5.3 Clash Mi profile and cellular pause sequence are unchanged.
An active VPN indicator does not establish that the developer endpoint accepts
connections. If a native connection error persists after the pause, verify
the same profile and iOS device support; collect the diagnostic log.

Validation in this workspace: Python patch compilation and application to
the same pinned partial upstream fixture, YAML/plist checks, and archive
integrity. The existing simulator QA includes acknowledgement/duplicate
completion invariants on the next Codemagic build. Xcode and the physical
iPhone were unavailable; this hotfix's runtime behavior has not been built
or confirmed here.
