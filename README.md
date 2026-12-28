# GHSTX 0.5.3 – iPhone (mobile beta)

The native iPhone build uses the pinned TLocation engine and a local Clash Mi profile. See [the installation and mobile-data guide](NOTICE.md) for steps, troubleshooting and safety notes. The existing Codemagic `ghstx-ios` workflow builds GHSTX-0.5.3-unsigned.ipa; the device build requires valid signing and physical-device testing. The older WireGuard profile is not used by this build.

The following describes the historical 0.1 preview, not the current native build.

# GHOST 0.1 — route studio

This is a local location and route preview, with experimental Windows USB commands.
There is no independent system-wide iPhone location provider. The iPhone version never changes other apps' location. No VPN, pairing records or special entitlements are required for the preview.

## Windows
Extract the whole archive. Open GHOST.exe (unsigned console launcher, needs Python 3.10+ on PATH) and keep its console open, or open web/index.html directly without Python for preview only. The browser uses local storage, so use the same launch method and browser to reopen saved routes. Export important routes as GPX.

Hold the map for half a second to set the preview, save a pin or add a stop. For a route choose Add stop two or more times, then Fit and Play. Drag the joystick and release to choose a location. Search accepts a city from the short preset list or decimal latitude, longitude. Use the mouse wheel or + and −. Grid is an offline coordinate background. The map needs internet and loads tiles directly from OpenStreetMap, revealing the visible area to its service. Map data © OpenStreetMap contributors, https://www.openstreetmap.org/copyright . Tiles may fail in file mode. The Web Mercator view ends near 85.05 degrees latitude.

## Optional Windows USB experiment
Only use a test phone you control. Simulation can affect other apps. Do not rely on it for navigation or safety. Setup-USB.cmd needs internet and installs pymobiledevice3 11.75.0 and dependencies into a local virtual environment. It does not install Apple drivers. Use compatible Apple device support, a trusted USB connection and Developer Mode on your test device. Open GHOST.exe and select iPhone. Check for exactly one connected device, then Set on iPhone for a single point. Check Maps independently. Clear simulation before disconnecting and verify real GPS has returned. If clearing fails, restart the device and verify. Closing the window does not guarantee a reset. Route playback and joystick movements never stream to the phone. Device support is unverified, including iOS 27.2.1.
Bridge listens on loopback port 49638. Keep the session URL private. It includes a local authorization token. Never upload device-env or pairing data to a repository.
Reference https://github.com/doronz88/pymobiledevice3

## iPhone source and Codemagic
Use only Ghost.swift, Icon.swift, Info.plist and codemagic.yaml at the root of a private Git repository connected to Codemagic. Run the ghost-ios workflow on macOS. It checks Swift types and builds for arm64 iPhone with an iOS 16 minimum. If successful it produces GHOST-unsigned.ipa plus a checksum. Sign with a compatible installer and a valid profile. No signing keys are included. Neither compilation nor device installation has been verified here.

Apple Maps provides search, pan, zoom, standard and satellite views. Hold the map and select Set location or Add route stop. Use the bookmark for saved routes and the menu for GPX, satellite, loop and undo. Preview runs in foreground with no PC connection. Search and map imagery may need internet. GPX is treated as a sequence of points, without original timestamps or road routing. Keep imports under 4 MB and 5000 points. Playback connects stops directly, intended for local routes, not long-distance navigation.

## Validation
From the Windows package root run node tests/geo.cjs, node tests/controls.cjs and python -B tests/bridge_test.py. These test math, simulated controls and command construction only. tests/ui.py is an optional browser smoke test requiring Chrome and a writable neighboring work directory. The sandbox did not allow a successful rendered browser test. No live GPS, signing or Codemagic run has been verified.
Rebuild launcher using the .NET Framework C# compiler with /out:GHOST.exe Launcher.cs.

