# Madake Slicer

Import an existing 3D model, slice it on your iPhone or iPad, and send it directly to a compatible Bambu Lab printer on your local Wi-Fi. Madake is open source and has been tested mainly on the X2D.

**[Get Madake Slicer on the App Store (free)](https://apps.apple.com/app/madake-slicer/id6851677117)** · [Try upcoming builds on TestFlight](https://testflight.apple.com/join/bW2eQ8rK) · iOS/iPadOS 17 or later.

The current App Store release is free. No Madake account, trial, or purchase is required. You can try importing and slicing without a printer.

In wider windows, the Printer tab shows the camera and controls side by side, and the 3D build-plate preview can grow taller.

Use **Projects → Add website** to save your own model-site shortcuts. The sites open in Madake's browser. Supported downloads can open directly in Madake. Tap the Safari icon to open the current page in your default browser.

Madake opens 3MF, STL, OBJ, STEP, AMF, and PLY files. For a standalone model, choose a printer, nozzle, and filament profile. Madake reads the embedded settings from Bambu 3MF projects. You can preview and arrange parts on a build plate, then slice it with Orca to create a print package. The **Printer** tab shows status and controls the printer over the local network.

## Try slicing without a printer

1. Download the [sample STL](docs/review-sample.stl) (a 15 × 15 × 2 mm rectangle) and save it to Files.
2. In Madake, open **Projects → Import model** and select the STL.
3. Choose a printer profile and filament, inspect the build plate, and tap **Slice build plate**. You can export the result without connecting a printer.

## LAN setup

On the printer, turn on **LAN Only** and enable **Developer Mode** in the same menu if the model offers it. On the X2D, both are under **Settings → LAN Only**. Developer Mode lets Madake send LAN commands.

Tap the printer name at the top of the **Printer** tab to switch printers or add one. Madake controls one printer at a time and stores each LAN access code in the iOS Keychain under the printer's serial number.

Enter the printer's IP address or hostname, serial number, and LAN access code on the **Printer** tab. Madake remembers the address and serial number and saves the access code after a successful connection. It reconnects when opened unless you disconnected manually. Madake subscribes to status reports, merges partial updates, and requests a full report on connection or when you refresh.

The connection uses CocoaMQTT 2.4.2 with TLS. Madake uses the Bambu printer CA from the pinned Orca Mobile source and expects the printer's serial number in its certificate. MQTT and supported camera connections use Mbed TLS to check the Bambu certificate chain, validity, key usage, and expected serial number. Older Bambu certificates can put the serial number in the Common Name. Madake rejects a connection if certificate validation fails. [CocoaMQTT](https://github.com/emqx/CocoaMQTT/tree/2.4.2) · [Bambu certificate validation](https://github.com/Doridian/OpenBambuAPI/blob/main/tls.md)

The Printer tab shows progress, remaining time, and reported temperatures. Pause, Resume, and Stop follow the current print state. The chamber light and speed mode appear when the printer reports them. Commands require a current status, and firmware and LAN settings determine which commands are available. [MQTT messages](https://github.com/Doridian/OpenBambuAPI/blob/main/mqtt.md) · [Bambu Lab Developer Mode](https://blog.bambulab.com/updates-and-third-party-integration-with-bambu-connect/)

## Uploading and printing

Orca can create a Bambu print package (`.gcode.3mf`). You can also import an existing package. Tap **Send to printer** and upload the package over FTPS, which uses the same printer certificate checks as MQTT. After the upload is verified, tap **Start with AMS** or **Start from external spool**.

The external-spool route supports one spool. For AMS, assign each used filament to a reported slot with the same material type. Madake sends both `ams_mapping` and `ams_mapping2`, including AMS HT slot identifiers. A print can use AMS slots or a single external spool. [LAN file transfer and start command](https://github.com/voska/bambu/blob/main/docs/protocol.md)

## Camera

Madake supports local JPEG streams on A1 and P1 models and RTSPS streams that use H.264. Availability depends on the model and firmware. On the X2D, H2D, and H2S, the printer may require **LAN Only Liveview** or **Local RTSP Stream** to be enabled in Settings. Madake shows setup instructions when the printer reports that RTSPS is disabled. Direct BRTC streaming remains unimplemented. Verify uploads, starting, and camera streams on the printer models you intend to support. [Local camera connections](https://github.com/Doridian/OpenBambuAPI/blob/main/video.md)

## Controls and language

Madake opens in English by default. Choose English, Dutch, or the system language under **Options → App → Language**. The live camera view has a fullscreen button.

**Options** shows reported lights, adjustable fans, print speed, and temperature controls. Features and limits vary by model. AMS controls include filament profiles and colors, RFID scanning on insertion, manual rescanning, auto-refill, and drying when the printer reports a compatible dryer. If a switch's current state is unavailable, the app offers separate On and Off actions where supported.

**Skip parts** is available when Madake recognizes the active print package and the package contains multiple valid object IDs. Verify settings and object commands on physical printers. [LAN commands](https://synman.github.io/bambu-printer-manager/mqtt-protocol-reference/)

## Printer compatibility

Madake aims to support Bambu Lab printers. It bundles the BBL profiles from the pinned Orca version. Orca reads the machine profile, nozzle configuration, and filament settings from the 3MF project. UpperV2 on the X2D was the initial test.

The connection screen shows the selected model and the reported firmware version. The LAN start command uses an SD-card path for A1 and P1 printers and numeric calibration flags for the H2 family and X2D. [Firmware and start commands](https://synman.github.io/bambu-printer-manager/mqtt-protocol-reference/) · [Local live view on X2D and H2](https://github.com/ClusterM/open-bamboo-networking/issues/105)

Track compatibility by model and firmware. Verify slicing, LAN upload and start, status, controls, and the camera on each printer. A bundled Orca profile confirms that a slicing profile is available.

## Initial sample

`X2D_V2.3mf` contains the **Bambu Lab X2D** profile, a 0.4 mm nozzle profile, and two plates named **UpperV2** and **BottomV2**. The file contains model data. It was used for import testing and is separate from the app.

On an iPhone 18 Pro, Orca generated 1,074,860 bytes of G-code for **UpperV2**. The output reports **Bambu Lab X2D 0.4 nozzle**, **Bambu PETG Basic**, 25 layers, and estimated filament use of 32.73 g. The last run still reported a nozzle-mapping warning for the second filament slot, which the output lists at 0.00 g. This test ended at G-code generation.

## OrcaSlicer on iPhone

Madake uses the Orca Mobile port, which builds `libslic3r` into a static `OrcaCore.xcframework` for iOS. The fork contains the **Bambu Lab X2D 0.4 nozzle** profile with two 0.4 mm nozzles. Its C++ interface opens Bambu Studio-style 3MF projects and slices one selected plate. The initial source review used commit `27e37d759cad2987abee6a76a63b47e1e26c177b`. [iOS build](https://github.com/angelo-hub/orcaslicer/blob/main/mobile/README.md) · [Engine API](https://github.com/angelo-hub/orcaslicer/blob/main/src/mobile/core/Session.hpp) · [X2D profile](https://github.com/angelo-hub/orcaslicer/blob/main/resources/profiles/BBL/machine/Bambu%20Lab%20X2D%200.4%20nozzle.json)

Madake connects the static engine to Swift through a small Objective-C++ bridge. Build the engine with the iOS build script and leave out the optional Python plugin runtime. The app serializes work through the bridge and monitors available memory during slicing. [Mobile port architecture](https://github.com/angelo-hub/orcaslicer/blob/main/docs/HLSD/mobile.md)

OrcaPad's App Store listing describes on-device slicing on iPhone and Bambu controls over LAN. Its version 1.1.8 release notes mention packaged plate data and previews for the X2D. [OrcaPad App Store listing](https://apps.apple.com/nl/app/orcapad-3d-printer-slicer/id6831437388) · [Release history](https://apps.apple.com/us/app/orcapad-3d-printer-slicer/id6831437388)

### Distribution

Madake and its statically linked Orca engine are distributed together under GNU AGPLv3. OrcaSlicer and the mobile fork publish their source under AGPLv3. We publish the full corresponding source, including patches and build inputs, with every binary release. [OrcaSlicer license](https://github.com/OrcaSlicer/OrcaSlicer/blob/main/LICENSE.txt) · [AGPLv3](https://spdx.org/licenses/AGPL-3.0-only.html)

Madake is available on the App Store. The distribution plan also includes a separate IPA alongside the corresponding source. OrcaPad offers a comparable example for an Orca-based app. Thunder and Voyager offer separate iOS builds. The [release notes](docs/app-store-release.md#distribution-terms) describe the distribution decision and the remaining questions about App Store terms.

### Build Orca for iPhone

Use the revision in [the source lock](Scripts/orca-source.env). From this project, run `Scripts/build-orca.sh /path/to/OrcaMobile`. This applies the Bambu 3MF project and plate-layout patches, builds the iPhone slice, and sets up static linking in Xcode. The build bundles the Bambu profiles. If you build without the native library, Madake can still import models and shows that Orca is unavailable.

Early development builds used a patched iPhone CI library. Release builds use the locked Orca source and the patches in `Scripts`. The generated `OrcaBuild` folder stays out of Git.

For FTPS, run `Scripts/build-transfer.sh /path/to/temporary-build-directory`. The script verifies the source archives and stages the static libraries in `TransferBuild`. You need Xcode, CMake, and curl.

Open `PrintLAN.xcodeproj` in Xcode. Select your development team and a connected iPhone in Xcode. Use a unique bundle identifier if needed. Import a test model through Files.

### Initial slicing test

Open `X2D_V2.3mf`, inspect both plates, and slice **UpperV2** on a physical iPhone. Compare material, nozzle selection, plate layout, start and end G-code, and estimated time with Bambu Studio. For LAN printing, also verify the exported package, plate metadata, and preview on the X2D.

## Release preparation

Madake Slicer is licensed under [GNU AGPLv3](LICENSE). See the [third-party notices](App/Legal/Notices.txt), [privacy policy](docs/privacy.txt), and [release instructions](docs/app-store-release.md). The [Orca source lock](Scripts/orca-source.env), source patches, SwiftPM lock, and build scripts are included. Keep binary releases paired with the exact source archive.
