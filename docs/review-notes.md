# App Review notes draft

Madake Slicer prepares and slices 3D models on the iPhone. With compatible Bambu Lab hardware, it can read printer status and send the user's print files and commands over the local network. Madake has no app account. The model sites in Projects are optional. **Projects → Add website** saves a local shortcut that opens in the built-in WebKit browser.

## Review without a printer

1. Save [review-sample.stl](review-sample.stl) to Files.
2. Open **Projects → Import model** and select the STL. Choose a printer profile and a filament, inspect the build plate, and tap **Slice build plate**. Slicing and exporting work without a printer.
3. Open **Printer → Options → Printer demo**. Choose a model and view its status, controls, filament layout and sample alerts. The demo uses local sample data.
4. Open **Printer → Options → About Madake Slicer** for the privacy policy, licenses and release source link.

The sample is an original 15 × 15 × 2 mm rectangle made for review. It can be copied and redistributed without restriction.

## Review with a printer

Make the compatible printer reachable from the iPhone. Enable LAN Only mode and Developer Mode where the printer requires them for LAN commands. Open the **Printer** tab and enter the printer model, local IP, serial and LAN access code. Use a disposable review printer credential when providing scripted hardware access.

With a print in progress, Madake can start a Live Activity and show progress on the Lock Screen and Dynamic Island. **Printer → Options → Notifications** controls Live Activities and optional local alerts. iOS delivers alerts for printer events Madake receives. The app uses no remote push server or background keep-alive.

Attach the recording of a real printer flow to App Review Information before submission. The demo works without hardware and does not transmit printer commands.
