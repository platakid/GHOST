# GHSTX 0.5.3 beta — validation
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
build log, and generated GHSTX-0.5.3-unsigned.ipa. Sign with your usual trusted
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
