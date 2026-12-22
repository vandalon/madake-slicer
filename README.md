# Madake Slicer

SwiftUI-prototype voor iPhone met iOS 17 of hoger. Open `PrintLAN.xcodeproj` in Xcode. Selecteer een iPhone en je eigen Development Team voor een ondertekende build.

Op het tabblad **Projecten** staan MakerWorld, Printables, Thingiverse, Thangs en Cults3D direct onder de importknop. Elke site opent in de ingebouwde browser. Ondersteunde downloads openen in Madake Slicer. Tik in de browser op het Safari-icoon om de huidige pagina in je standaardbrowser te openen.

Madake Slicer opent 3MF, STL, OBJ, STEP, AMF en PLY. Kies bij een los model een printer, nozzle en filamentprofiel. Een Bambu 3MF-project gebruikt de instellingen uit het bestand. Orca toont het model op de bouwplaat, verwerkt de plaatsing en maakt een printpakket. Het tabblad **Printer** toont de printerstatus en ondersteunt LAN-bediening.

## LAN-koppeling

Tik op het model bovenaan het printerscherm om naar een opgeslagen printer te wisselen of een printer toe te voegen. Madake bedient één printer tegelijk en bewaart de LAN-code per serienummer in de iOS-sleutelhanger.

Vul op het tabblad **Printer** het IP-adres of de hostnaam, het serienummer en de LAN-toegangscode in. Het adres en serienummer worden lokaal onthouden. Na een geslaagde verbinding wordt de toegangscode per serienummer in de sleutelhanger van deze iPhone bewaard. PrintLAN probeert bij het openen opnieuw te verbinden, behalve wanneer je de verbinding handmatig hebt verbroken. De app abonneert zich op de statusmeldingen van de gekozen printer en voegt gedeeltelijke meldingen samen. Voor de eerste status of een handmatige verversing vraagt hij een volledig rapport op.

De koppeling gebruikt CocoaMQTT 2.4.2 met TLS. Ze gebruikt de Bambu-printer-CA uit de gekozen Orca Mobile-bron en het serienummer als verwachte servernaam. MQTT en de camera gebruiken Mbed TLS om de Bambu-keten, geldigheid, het sleutelgebruik en het verwachte serienummer te controleren. Voor oudere Bambu-certificaten kan het serienummer in de Common Name staan. Een mislukte certificaatcontrole blokkeert de koppeling. [CocoaMQTT](https://github.com/emqx/CocoaMQTT/tree/2.4.2) · [Bambu-certificaatvalidatie](https://github.com/Doridian/OpenBambuAPI/blob/main/tls.md)

Het printerscherm toont voortgang, resterende tijd en gemelde temperaturen. Pauzeren, hervatten en stoppen zijn gekoppeld aan de gemelde printstatus. De lamp en snelheidsmodus worden getoond als de printer die waarden rapporteert. Handelingen vereisen een recente status. Of deze opdrachten beschikbaar zijn, hangt af van de firmware en de lokale modus. [MQTT-berichten](https://github.com/Doridian/OpenBambuAPI/blob/main/mqtt.md) · [Bambu Lab over Developer Mode](https://blog.bambulab.com/updates-and-third-party-integration-with-bambu-connect/)

## Verzenden en printen

Na het slicen maakt Orca ook een Bambu-printpakket (`.gcode.3mf`). Je kunt zo'n pakket ook direct importeren. Kies **Naar printer** en upload het pakket via FTPS. De verbinding gebruikt dezelfde certificaatcontrole als MQTT. Na een geslaagde upload kun je apart bevestigen dat de printer mag starten. De externe route ondersteunt één spoel. Voor AMS kies je per gebruikt projectfilament een gemeld slot met hetzelfde materiaaltype. De app stuurt zowel `ams_mapping` als `ams_mapping2`, inclusief de slotcodering van AMS HT. Gemengde toewijzingen met AMS en externe spoelen worden nog niet aangeboden. [LAN-bestandsoverdracht en printopdracht](https://github.com/voska/bambu/blob/main/docs/protocol.md)

## Camera

Het printerscherm kan de lokale JPEG-stream van A1- en P1-modellen en RTSPS met H.264 tonen. Ondersteuning hangt af van wat model en firmware lokaal aanbieden. Op de X2D, H2D en H2S kan **Instellingen → Algemeen → LAN Only Liveview** of **Local RTSP Stream** nodig zijn. De app herkent wanneer de printer RTSPS als uitgeschakeld meldt en toont deze instructie. Een rechtstreekse BRTC-stream is niet geïmplementeerd. Upload, starten en beide cameraverbindingen moeten nog op echte printers worden gecontroleerd. [Lokale cameraverbindingen](https://github.com/Doridian/OpenBambuAPI/blob/main/video.md)

## Bediening en taal

Madake Slicer opent standaard in het Engels. In **Options → App → Language** kun je Engels, Nederlands of de systeemtaal kiezen. Het livebeeld heeft een knop voor volledig scherm.

**Options** toont de gemelde lampen en regelbare ventilatoren, printsnelheid en temperatuurbediening. Per model gelden verschillende functies en grenzen. Voor een aangesloten AMS zijn er filamentprofielen en kleur, RFID-scannen bij het plaatsen, handmatig opnieuw lezen, auto-refill en drogen op een gemelde droogunit. Een schakelfunctie zonder gemelde stand toont aparte aan- en uitacties.

Onderdelen overslaan verschijnt alleen als PrintLAN het lopende pakket herkent en dat pakket meerdere geldige object-ID’s bevat. De instellingen en objectopdrachten moeten nog op echte printers worden gecontroleerd. [LAN-opdrachten](https://synman.github.io/bambu-printer-manager/mqtt-protocol-reference/)

## Ondersteunde printers

Het doel is ondersteuning van alle Bambu Lab-printers. De app bundelt de BBL-profielen die bij de gekozen Orca-versie horen. Orca leest het machineprofiel, de nozzleconfiguratie en de filamentinstellingen uit het 3MF-project. UpperV2 op de X2D is de eerste proef.

Het verbindingsscherm toont het gekozen model en de gemelde firmwareversie. De LAN-startopdracht gebruikt een SD-pad voor A1/P1 en numerieke kalibratievelden voor de H2-familie en X2D. [Firmware- en startopdrachten](https://synman.github.io/bambu-printer-manager/mqtt-protocol-reference/) · [Lokale liveview op X2D/H2](https://github.com/ClusterM/open-bamboo-networking/issues/105)

Houd ondersteuning per model en firmware bij. Controleer per model of de app een passend bestand kan slicen, via LAN versturen en starten. Controleer status, bediening en camera ook op het toestel. Een Orca-profiel alleen bevestigt nog geen LAN- of cameraondersteuning.

## Eerste bestand

`X2D_V2.3mf` bevat het printerprofiel **Bambu Lab X2D**, nozzleprofiel 0,4 mm, en de bouwplaten **UpperV2** en **BottomV2**. Het bevat geen G-code. Het bestand is gebruikt voor de importcontrole en zit niet in de app.

De test op een iPhone 18 Pro is geslaagd. Orca maakte voor **UpperV2** 1.074.860 bytes G-code. De teruggelezen uitvoer vermeldt **Bambu Lab X2D 0.4 nozzle**, **Bambu PETG Basic**, 25 lagen en 32,73 g geschat filamentgebruik. De laatste testrun meldt nog een nozzle-mappingwaarschuwing voor het tweede filamentslot, waarvoor de uitvoer 0,00 g vermeldt. Een fysieke print is nog niet uitgevoerd.

## OrcaSlicer op iPhone

Orca is de gekozen kandidaat voor het prototype. De mobiele Orca-port bouwt `libslic3r` als een statisch `OrcaCore.xcframework` voor iOS. In de fork staat het exacte **Bambu Lab X2D 0.4 nozzle**-profiel, met twee nozzles van 0,4 mm. De C++-interface kan Bambu Studio-achtige 3MF-projecten met meerdere bouwplaten openen en één geselecteerde plaat slicen. De broncheck is gedaan op commit `27e37d759cad2987abee6a76a63b47e1e26c177b`. [iOS-build](https://github.com/angelo-hub/orcaslicer/blob/main/mobile/README.md) · [Engine-API](https://github.com/angelo-hub/orcaslicer/blob/main/src/mobile/core/Session.hpp) · [X2D-profiel](https://github.com/angelo-hub/orcaslicer/blob/main/resources/profiles/BBL/machine/Bambu%20Lab%20X2D%200.4%20nozzle.json)

Behoud de SwiftUI-app. Bouw alleen de statische engine met het iOS-buildscript, zonder de optionele Python-pluginruntime. Gebruik een kleine Objective-C++-brug naar Swift. Laat import, slicen en export op een seriële worker draaien. Gebruik de voortgangs- en annuleringsfuncties van de engine en bewaak het geheugen tijdens slicing. [Architectuur van de mobiele port](https://github.com/angelo-hub/orcaslicer/blob/main/docs/HLSD/mobile.md)

Er is een Nederlands App Store-precedent. **OrcaPad** vermeldt lokaal slicen op de iPhone en Bambu-bediening via LAN. Versie 1.1.8 noemt specifiek verpakte plaatdata en previews voor de X2D. Dit zijn claims uit de winkelpagina en releasenotities. [Nederlandse App Store](https://apps.apple.com/nl/app/orcapad-3d-printer-slicer/id6831437388) · [Releasenotities](https://apps.apple.com/us/app/orcapad-3d-printer-slicer/id6831437388)

### Distributie

PrintLAN mag als open source worden uitgebracht. Voor een release met de ingebouwde Orca-engine kiezen we AGPLv3 voor het gecombineerde werk.

OrcaSlicer en de onderzochte mobiele fork publiceren AGPLv3. In de licentiebestanden is geen App Store-uitzondering aangetroffen. Privé bouwen en testen is mogelijk onder §2. Voor verspreiding behandelen we PrintLAN en de statisch gelinkte engine als één AGPL-werk, met de volledige bijbehorende broncode per release, inclusief patches en buildmateriaal. [OrcaSlicer-licentie](https://github.com/OrcaSlicer/OrcaSlicer/blob/main/LICENSE.txt) · [AGPLv3](https://spdx.org/licenses/AGPL-3.0-only.html)

Het releaseplan is om Madake met Orca via de App Store aan te bieden en bij elke release ook de bijbehorende broncode en een losse `.ipa` te publiceren. OrcaPad is het vergelijkbare App Store-voorbeeld voor Orca. Thunder en Voyager bieden ook een losse iOS-build aan. De [release-instructies](docs/app-store-release.md#distribution-terms) leggen dit besluit en de resterende onzekerheid over de distributievoorwaarden vast.

### Orca-build voor iPhone

Gebruik de hierboven genoemde Orca Mobile-commit. Voer `Scripts/build-orca.sh /pad/naar/OrcaMobile` uit vanuit het PrintLAN-project. Het script past patches toe om de projectinstellingen en bouwplaatindeling van een Bambu-3MF over te nemen, bouwt de iPhone-slice en stelt het Xcode-project in om die statisch te linken. De Bambu-profielen worden meegebundeld. Een build zonder de native library toont de importfunctie en meldt dat Orca ontbreekt.

Eerdere ontwikkelbuilds gebruikten een aangepaste iPhone-CI-library. De Release-build is opgebouwd uit de vastgelegde Orca-broncode met de patches uit `Scripts`. De gegenereerde `OrcaBuild`-map wordt niet aan Git toegevoegd.

Bouw voor FTPS ook de iOS-libraries met `Scripts/build-transfer.sh /pad/naar/tijdelijke-bouwmap`. Het script controleert de bronarchieven en plaatst de statische libraries in `TransferBuild`. Hiervoor heb je Xcode, CMake en curl nodig.

Gebruik in Xcode een eigen Development Team, een unieke bundle-ID als nodig, en selecteer de aangesloten iPhone. Importeer daarna het testbestand via Bestanden.

### Eerste slicetest

Open `X2D_V2.3mf` met de engine, controleer beide platen en slice alleen **UpperV2** op een fysieke iPhone. Vergelijk met Bambu Studio op materiaal, nozzlekeuze, plaatindeling, start- en eind-G-code en geschatte tijd. Voor LAN-printen moet daarna ook het printpakket met plaatmetadata en preview op de X2D worden getest.

## Release preparation

Madake Slicer is licensed under [GNU AGPLv3](LICENSE). See the [third-party notices](App/Legal/Notices.txt), [privacy policy](docs/privacy.txt), and [App Store release notes](docs/app-store-release.md). The [Orca source lock](Scripts/orca-source.env), source patches, SwiftPM lock, and build scripts are included. Keep binary releases paired with the exact source archive. The current development binary is for local verification.
