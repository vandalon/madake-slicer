# App Store release

## GitHub Actions

The **Build Madake for iPhone** workflow uses GitHub's standard macOS 26 Intel runner with Xcode 26.6. The app and native libraries target iPhone arm64 devices. For a manual run, select **Use the Xcode 27 runner** to build with Xcode 27.2. The Orca cache is keyed to the runner architecture and Xcode build. Each run builds the pinned Orca and transfer libraries and keeps the unsigned IPA, matching source archive, and checksums as a single artifact for three days. The app links to that workflow run. For a public release, use a durable release page as the source URL and attach the matching archive there. [GitHub Actions storage limits](https://docs.github.com/en/billing/concepts/product-billing/github-actions)

## Build and source

Earlier development builds used a patched prebuilt Orca archive. The Release build uses the pinned Orca Mobile source in `Scripts/orca-source.env`, built with the patches used by `Scripts/build-orca.sh`. The iOS patch uses Apple CommonCrypto for the Bambu 3MF file checksum. The local Release executable links the CommonCrypto checksum functions and contains no legacy OpenSSL implementation. Verify the archive and signed executable for each release. Keep the exact Xcode, SDK, patches, app commit and dependency versions with it.

Madake modifies the upstream Orca iPhone build and 3MF handling. The patch set contains the MPFR build fix, 3MF import and export changes for Bambu projects, and the iOS checksum dependency change. These changes were prepared in December 2026.

Use `Scripts/archive-source.sh` to gather Madake, the pinned and patched Orca tree, cached native dependency inputs, SwiftPM source at the locked revisions, and the curl and Mbed TLS source tarballs. Check the bundle on a clean machine and make the matching archive available with the binary release. Preserve the existing notices and license terms, including any requirements for replacing or relinking the statically linked LGPL libraries.

From the unpacked source bundle, run these commands before opening the Xcode project. The scripts need macOS, Xcode, CMake, Ninja, Git and Python 3. SwiftPM resolves the same revisions in `Package.resolved`; the package source archives are included so the inputs remain available.

```sh
cd MadakeSlicer
Scripts/build-orca.sh ../OrcaMobile
Scripts/build-transfer.sh ../Dependencies/Transfer
open PrintLAN.xcodeproj
```

To rebuild with a modified static library, edit its sources and rebuild the dependency and Orca core before opening the Xcode project. The resulting `OrcaCore.xcframework` is linked into Madake. Use your own Apple signing identity to install the modified app on your device. Check the linked dependency's own license and verify this rebuild from the published archive before distribution.

Build 73 was verified by rebuilding the native dependencies, Orca and the transfer libraries from the published source inputs, then linking the iPhone app against the rebuilt libraries with Xcode 27.2. A separate verification rebuilt libnoise with a marker in `noisegen.cpp` and confirmed that the modified object was linked into the iPhone executable. The published IPA was built with the unchanged library.

## Distribution terms

The combined app and statically linked Orca core use AGPLv3. Publish the exact corresponding source with each distributed binary. Keep the binary build number and source archive together on the public release page. Set `MADAKE_SOURCE_URL` to that page and verify the link in the built app. Label the separate `.ipa` as unsigned. To install it, use a signing and provisioning method supported for your device.

The maintainer chose to proceed with App Store distribution with Orca included. Publish a separate `.ipa` alongside the exact source archive. OrcaPad lists OrcaSlicer and AGPLv3 in the App Store. Thunder and Voyager offer both an App Store build and a separate `.ipa`. The maintainer considers the distribution decision settled based on these examples. The compatibility of Apple's terms with AGPL §§10 and 12 for Madake's build has yet to be verified independently.

- [AGPLv3](https://spdx.org/licenses/AGPL-3.0-only.html)
- [Apple Developer Program License Agreement, Schedule 1 and Exhibit B](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)
- [OrcaPad App Store listing](https://apps.apple.com/us/app/orcapad-3d-printer-slicer/id6831437388)
- [Thunder iOS downloads](https://github.com/thunder-app/thunder#ios)
- [Voyager 2.49.1 release files](https://sourceforge.net/projects/voyager-for-lemmy.mirror/files/2.49.1/)

## Bambu resources

The iPhone bundle ships the JSON printer, process, and filament presets from the BBL collection in the pinned Orca Mobile tree. The source archive includes these files and the upstream AGPLv3 license. Orca documents the BBL presets as part of its shipped profile system. The app preserves the upstream attribution and states where recipients can find the exact source. [Orca profile documentation](https://github.com/OrcaSlicer/OrcaSlicer/wiki/how_to_create_profiles) · [OrcaSlicer license](https://github.com/OrcaSlicer/OrcaSlicer/blob/main/LICENSE.txt)

The bundled `BambuPrinterCA.pem` matches `resources/cert/printer.cer` byte for byte in both the pinned Orca Mobile tree and Bambu Lab's public AGPLv3 Bambu Studio repository. The app uses that public trust data to authenticate LAN connections. Keep its provenance and upstream attribution with the release. [Bambu Studio certificate](https://github.com/bambulab/BambuStudio/blob/master/resources/cert/printer.cer) · [Bambu Studio license](https://github.com/bambulab/BambuStudio/blob/master/LICENSE)

Madake uses its own plate renderer and diagnostic text. The release excludes Bambu bed artwork, product images, and the vendor HMS message catalog. The app and its matching source archive include the numeric notice actions extracted from the pinned Orca release. The diagnostics log records codes reported by the printer.

## App Review

- The verified development build uses Xcode 27.2 and the iOS 27.2 SDK, targets iOS 17, and contains the generated `UILaunchScreen` key. Check these values again in the submitted archive. [Apple submission requirements](https://developer.apple.com/app-store/submitting/)
- Host the privacy policy at a public HTTPS URL and enter it in App Store Connect. Set `MADAKE_PRIVACY_URL` to that URL and `MADAKE_SOURCE_URL` to the exact release's source page. Madake includes the local policy and notices under Printer → Options → About Madake Slicer.
- Confirm the signed archive's privacy report, including Swift packages and native libraries. The application manifest covers local preferences, file metadata and on-device timers. The local Release executable did not import `statfs` or `fstatfs`. Repeat the check on the submitted archive. Verify the App Privacy answers against the released app and third-party browser behavior. Complete Apple's encryption/export questions for the actual bundled libraries and territories.
- Keep the browser on WebKit. Imported models are files for local preview and slicing. The app does not run code downloaded from model sites. Document the terms or authorization for each third-party site shown in Projects before release. If a link or in-app integration lacks the needed permission, resolve that before including the site in the submitted build.
- Projects accepts custom website addresses and can browse beyond the bundled sites. Declare unrestricted web access in the App Store Connect age-rating questionnaire. Use the rating App Store Connect calculates for each storefront. [Apple age rating definitions](https://developer.apple.com/help/app-store-connect/reference/age-ratings-values-and-definitions/)
- Sign the embedded `PrintLiveWidget` extension with its own matching App ID and distribution profile. Check the host and extension build numbers and validate the signed archive. Demonstrate Live Activities and optional local print alerts in the review notes. Updates depend on incoming LAN status while iOS lets Madake run. [App Review Guidelines 2.5.4 and 2.5.16](https://developer.apple.com/app-store/review/guidelines/#software-requirements)
- Model sites expose community content and some sell digital files. Review each site’s in-app web experience for Guidelines 1.2, 3.1 and 5.2.2, including mature content defaults, reporting, tracking and checkout. A creator’s license covers use of that model. Permission to embed or integrate the service is a separate question. [Printables terms](https://www.prusa3d.com/page/terms-of-service-of-printables-com_231249/) · [Thangs terms](https://thangs.com/resources/legal/terms-and-conditions) · [Apple web-view privacy guidance](https://developer.apple.com/support/user-privacy-and-data-use/)
- Use the [review notes draft](review-notes.md) and [original STL sample](review-sample.stl). Add a video of the local hardware flow. Include those details in review notes and explain explicitly that pairing requires a supported Bambu printer, the same network and its LAN access code.
- Complete public support contact and URL, age rating, screenshots, app name, privacy metadata, and trademark/service authorization where required. Madake is independent of Bambu Lab. Submit through App Store Connect only after the open items are resolved.

[App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) · [Required reason APIs](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api) · [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/) · [Apple encryption export guidance](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/)
