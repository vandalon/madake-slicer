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

## Store-only trial and one-time unlock

The App Store edition is planned as a free download with a **7-day Trial** non-consumable at Apple’s free price tier and a separate paid **Full Unlock** non-consumable. The trial expires without an automatic charge. Show the trial duration, which features require purchase after expiry, and the localized unlock price before the user starts the trial. Offer purchase restoration.

The GitHub edition and corresponding source remain available without the Store purchase gate. Add the StoreKit flow to the App Store edition, choose the unlock price and scope, and verify trial expiry and restoration in the sandbox before submission. Add the two products to App Store Connect and include trial and restore instructions in App Review notes. [App Review Guidelines 3.1.1](https://developer.apple.com/app-store/review/guidelines/#in-app-purchase)

## Signing and release files

Xcode needs App Store distribution signing for both the app and its embedded widget. Verify that the paid Developer Program team owns both IDs. Archive the same commit that supplies the corresponding source. Set `MADAKE_PRIVACY_URL` to the policy above and `MADAKE_SOURCE_URL` to the durable release page. Validate the signed archive in Xcode Organizer before upload. Publish the exact source archive with the release. [Release instructions](app-store-release.md)
