# Bambu LAN diagnostics

The MQTT status report carries two diagnostic channels. The app combines them for display, while keeping their meaning separate.

| Field | What it tells us |
| --- | --- |
| `print_error` | One job-related error code. Zero means this field has no error. `mc_print_error_code` is a fallback when the main field is absent. |
| `hms[]` | Health Management System entries for conditions such as hardware faults, camera issues and maintenance. Each entry supplies `attr` and `code`. Some reports also include timestamps. |
| `gcode_state` | Whether the job is running, paused or in another state. This is separate from the severity of a diagnostic. |

For a long HMS code, use the module, instance and part bytes from `attr`, then the severity and diagnostic number from `code`. Orca treats the lowest byte of `attr` as reserved. The documented bit layout does not supply an active or acknowledged flag. A severity called Serious means the code has that severity. It does not say whether this occurrence is still active.

The X2D sent multiple full `push_status` reports with `gcode_state: RUNNING`, `print_error: 0`, `mc_print_error_code: "0"` and these HMS entries.

| attr | code | Display code | Local description |
| ---: | ---: | --- | --- |
| 83,952,640 | 196,610 | `0501 0400 0003 0002` | Threaded rods need lubrication. |
| 83,886,336 | 131,083 | `0500 0100 0002 000B` | The X2D catalog contains the identifier with an empty description. |

Madake calls the second entry “Still reported · active state unknown” in this running, zero-job-error state. The “No longer reported” row is Madake’s own one-entry session history. It records a code that disappeared from the latest diagnostic report. On incremental reports, omitted fields retain their previous values and an explicit empty HMS array clears the HMS list. The order of HMS entries does not establish which is active.

The X2D sent `ts_boot` and `ts_unix` with both entries. Both fields stayed fixed across seven reports. One wall-clock value was ahead of the time on the Mac that collected the report, with no timezone supplied. Madake compares the raw `ts_unix` values only to distinguish a newly reported occurrence of the same code.

When the same job goes from paused to printing, older retained error entries move to the diagnostics details with the label “Printing resumed”. A fresh pause removes that suppression. A changed event timestamp also lets the new occurrence be evaluated on its own. This records the state of the print. It does not confirm that an underlying hardware or maintenance condition is gone.

Bambu Studio has error acknowledgment and retry actions tied to specific errors and jobs. A status refresh reads the current state. It does not acknowledge the alert or change the device state. For this investigation only status was requested.

- [Bambu X2D manual](https://csm.bblcdn.com/hub/7c58718aaa2e40edab56efb87419a96a.pdf#page=19)
- [Bambu Studio status and error handling](https://github.com/bambulab/BambuStudio/blob/master/src/slic3r/GUI/DeviceManager.cpp)
- [HMS bit layout](https://github.com/ClusterM/open-bamboo-networking/blob/master/research/12.01-status.md)
- [Independent LAN observations](https://synman.github.io/bambu-printer-manager/data-dictionary/)
