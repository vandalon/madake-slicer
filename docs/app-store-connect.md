# Madake Slicer submission worksheet

## App information

| Field | Draft |
| --- | --- |
| App name | Madake Slicer |
| Subtitle | Local 3D slicing and control |
| Primary category | Utilities |
| Primary language | English |
| SKU | madake-slicer-ios |
| App and extension IDs | nl.printlan.prototype and nl.printlan.prototype.PrintLiveWidget |
| Privacy policy | https://raw.githubusercontent.com/vandalon/madake-slicer/main/docs/privacy.txt |
| Support URL | https://github.com/vandalon/madake-slicer/issues |
| Keywords | 3d printing,slicer,orca,3mf,stl,lan,printer,ams |

## Store description

Prepare and slice 3D models on your iPhone or iPad. Open a 3MF, STL, OBJ, STEP, AMF, or PLY file, arrange the parts on a build plate, and generate print files on your device with Orca.

Connect to a compatible Bambu Lab printer over your local network to send prints, check progress, view a supported camera, and manage filament. Live Activities show progress on the Lock Screen and on iPhones with Dynamic Island. Updates depend on Madake receiving status from the printer.

No Madake account is required. Madake Slicer is an independent open-source app.

## App Privacy, age rating, and export

- Declare unrestricted web access because users can open websites of their choice in WebKit. Complete the other age-rating questions based on the submitted build. [Apple age rating definitions](https://developer.apple.com/help/app-store-connect/reference/age-ratings-values-and-definitions/)
- Verify the signed archive’s privacy report and the App Privacy disclosures against the app and SDK behavior. Madake has no developer-operated account, telemetry, or cloud print service. The WebKit browser loads sites the user chooses. [App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)
- The build uses platform TLS and bundles standard TLS via curl and Mbed TLS for printer transfer. Complete Export Compliance for the distribution territories and attach any required documentation. [Apple export compliance documentation](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/)
- Supply screenshots of the final iPhone and iPad build, a support contact, and [review instructions](review-notes.md) with the hardware demo video and sample STL.

## Free App Store release

The current App Store release is free and does not use a trial, subscriptions, paid unlocks, or purchase restoration. Keep the App Store price free and verify access on a fresh install and upgrade before submission. Do not configure purchase products for this release.

## Signing and release files

Xcode needs App Store distribution signing for both the app and its embedded widget. Verify that the paid Developer Program team owns both IDs. Archive the same commit that supplies the corresponding source. Set `MADAKE_PRIVACY_URL` to the policy above and `MADAKE_SOURCE_URL` to the durable release page. Validate the signed archive in Xcode Organizer before upload. Publish the exact source archive with the release. [Release instructions](app-store-release.md)
