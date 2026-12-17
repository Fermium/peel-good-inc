# Brother PT-P750W in Peel Good: plan

Research date 2026-12-13. Evidence: `report.md` (one section per route or library) and `results/*.json` next to this file.

## The printer

- **Model:** Brother PT-P750W, a P-touch tape printer. It takes TZe tape from 3.5 to 24 mm and HSe heat-shrink tube.
- **Head:** 128 dots at 180 dpi, which prints at most 18.1 mm across 24 mm tape. A high-resolution mode gives 360 dpi along the feed.
- **Cutter and colour:** full and half cut. It prints one colour; it reports the tape and text colour but can't print two colours.
- **USB:** `04f9:2062`, printer class 7/1/2 with bulk in and out, serial `000D5G936714`, device ID `CMD:PT-CBP`. It has no IPP-over-USB.
- **Wi-Fi:** DHCP address `ptouch-p750w.lan` (192.168.1.126). Bonjour shows `Brother PT-P750W` on `_pdl-datastream` (port 9100), `_printer` (LPD) and `_http`, with no `_ipp`, so AirPrint is off or the firmware is old.
- **Reachability:** about 20 minutes after it was first seen, it stopped answering ping, 9100 and SNMP, and it was still down at the end of the session. It is probably asleep or powered off, which matches what labelyard saw: PT printers sleep after about 5 minutes idle.
- **Drivers on this Mac:** none installed. Brother ships no CUPS driver for current macOS, only AirPrint (after a firmware update) and P-touch Editor.

## Recommendation

**USB and Wi-Fi: Peel Good speaks Brother's raster protocol itself, the way it already speaks ZPL to Zebras.** No driver and no CUPS queue.

- **USB:** the raster job goes over IOUSBHost bulk pipes. Status comes from `ESC i S` on the same pipe: tape width, tape type, cover open, no tape, cutter jam and print finished.
- **Wi-Fi:** the same raster job goes over TCP 9100. The printer doesn't answer status on 9100, so status comes from SNMP: Brother OID `1.3.6.1.4.1.2435.3.3.9.1.6.1.0` returns the same 32-byte block. The label counter (`prtMarkerLifeCount`) confirms that the labels printed.
- **One printer, two links:** it is remembered once by serial, with a USB link and a network link, preferring USB when the cable is attached (as Zebras do). It never falls back to a different printer.
- **Rejected:**
  - AirPrint as the main path: it needs a firmware update first, the media and cut handling are unknown, and Apple's pipeline would rescale and dither the label a second time.
  - Brother's SDKs: b-PAC is Windows only, and the Mobile SDK is closed source with no macOS version.
  - Python, C and Rust libraries: they need a runtime, are GPL or LGPL, or are thinly tested on the P750W.
- **PTouchKit:** a three-week-old Apache-2.0 Swift package. Use it, and the `ptouch` Python library, only to check bytes in tests, not as dependencies.

## What changes in Peel Good (rough size)

Medium: about 1,500 to 2,000 lines with tests, about 1 to 2 weeks. Same shape as the Zebra work.

1. **`LabelKit/BrotherRaster.swift` (new, about 300 lines).**
   - Tape table: printable dots and margins per width, from the Brother reference.
   - Job encoder: invalidate, `ESC @`, `ESC i a 1`, `ESC i z`, `ESC i M` (auto cut), `ESC i K` (half cut, chain), `ESC i d` margin, PackBits compression, `G`/`Z` rows, `FF`/`^Z` at the end.
   - Parser for the 32-byte status block.
   - Golden-byte tests against `ptouch` and PTouchKit.
2. **Transport (about 300 lines).**
   - Generalise `ZebraUSB.swift`'s class 7/1/2 channel to vendor `0x04f9`.
   - Reuse the 9100 socket code.
   - Add a small SNMP v1/v2c GET over UDP, hand-written BER with no dependency.
   - Detect PID `0x2065` and say "turn Editor Lite off: hold the Editor Lite button until the lamp goes out".
3. **Printer model (about 300 lines).**
   - A remembered Brother profile next to the Zebra profiles in `PeelGoodCore/Zebras.swift`, or a shared "direct printer" type.
   - USB and SNMP serials must be matched to the same printer: USB gives "000" plus the last nine digits of the serial.
   - `PrinterInfo` gets a tape link next to `zebraLinks`.
   - `LabelPrint.send` gets a third branch: PDF to 1-bit bitmaps at 180 dpi with `LabelRaster`, then the raster job.
4. **Sizes and eligibility (the biggest design change).**
   - Today a printer is offered only if it takes 4×6 (`PrinterResolver.eligible`, `PrinterInfo.isLabelPrinter`), which hides every tape printer.
   - A tape printer needs a fixed width (the loaded tape, read from status) and a free length (24.5 mm to 1 m).
   - The composer must lay the label across 128 dots, centred on the tape's printable dots.
   - Rules that ask for a size the tape can't take must fail with `PrinterUnavailable.size` rather than going elsewhere.
5. **Copies and cutting.**
   - Send all copies as one job with half cuts, which leaves about 5 mm of blank tape between labels. Separate jobs leave about 22.5 mm before every label.
   - Add a per-printer or per-rule choice: half cut, full cut or chain.
6. **UI, CLI, API and MCP (about 300 lines).**
   - Add the printer from USB or from Bonjour/IP, like Zebra setup.
   - Show the loaded tape ("24 mm black on white").
   - Add a `brother://host` or `brother://usb` name for the CLI.
   - Add a test label.
7. **Bonjour and fixed IP.**
   - Find the printer by its `_pdl-datastream` name and by a typed IP. Both must end up as the same remembered printer, and a changed DHCP address must be followed.
   - If a CUPS entry for the same printer appears later (for example AirPrint after a firmware update), show it as the same printer, or hide it, never as a second target.
   - Test both ways: found over Bonjour, and added with a fixed IP while it is also advertised over Bonjour under the same name.

## Risks

- **Printer asleep on Wi-Fi.** Connect needs retries and a plain "printer asleep or off" message. A job must wait or fail and must never go to another printer.
- **Status on Wi-Fi depends on SNMP.** If SNMP is off, it has to be enabled on the printer's web page, or Peel Good prints "sent, not confirmed".
- **Conflicting docs on `ESC i S` over USB.** Brother's command table says the P750W doesn't support it, while the same document describes the reply. Most tools read it over USB. One read-only check on this unit settles it.
- **Editor Lite mode** makes it a USB drive. Only one app can hold the USB interface at a time; P-touch Editor running would block Peel Good.
- **Narrow labels are a new layout case.** 18 mm of printable height changes how Fill, Fit, barcode snapping and rules behave. A QR code needs at least one dot per module, so 12 mm tape is about the minimum for a URL.
- **Docs licence.** The Brother PDF may be used to drive your own printer but not redistributed. Cite it; don't commit it.

## What Davide does

1. Nothing to install: skip Brother's driver; P-touch Editor is not needed.
2. Keep the Editor Lite lamp off. Hold the Editor Lite button until the green lamp goes out.
3. On Wi-Fi: give the printer a DHCP reservation or a fixed IP. Wake it (press power) when asked, so the read-only checks can run: SNMP status, and `ipptool get-printer-attributes` if port 631 answers.
4. Optional: update the firmware with P-touch Update Software, which may turn on AirPrint. Not required for this plan.
5. Approve one test print on 12 or 24 mm tape when the encoder is ready. Before that, nothing is printed.

## Method

- **Deep-Research-skills:** cloned from github.com/Weizhena/Deep-Research-skills into a temporary directory, not into `~/.claude`. PyYAML was installed in a venv there.
- **Workflow:** I followed its outline, deep and report steps: `outline.yaml` (12 items), `fields.yaml`, one JSON per item in `results/` validated with its `validate_json.py` (12 of 12 pass), and `report.md` built by `generate_report.py`.
- **Departures from the skill:** its AskUserQuestion prompts were answered with defaults (time range unlimited, preferring 2024 to 2026; no existing field file). The per-item web-search agents were run in this session rather than as sub-agents, per the dispatch rules.
- **Printer checks:** all read-only, with nothing sent to the printer: `system_profiler`, `ioreg`, `lpstat`, `lpinfo`, `dns-sd`, ping and port probes, and SNMP gets that timed out.

## Waking the printer over the network (checked 2026-12-13)

- **Wake-on-LAN: no.** At 17:23 the printer was on and answered `ESC i S` at once over USB (24 mm laminated tape, black on white, no errors), but its Wi-Fi was gone: ARP incomplete, no Bonjour, no ping, nothing on 9100 or SNMP.
- **The test:** a magic packet to its MAC (subnet broadcast, global broadcast and directed, UDP ports 9 and 7), then ping every second for 90 s and three tries on 9100 and SNMP. Nothing answered. With the radio off, a first connection can't wake it either.
- **Brother's documentation:** the PT-P750W online user guide (Printer Setting Tool for Windows, P-touch Utility for Mac, Basic and General tabs) has no Wake-on-LAN and no sleep timer, only:
  - "Auto power off when AC adapter is connected": Off, 10 to 50 min, 1, 2, 4, 8 or 12 h.
  - The same on battery: Off, 10 to 60 min.
  - "Network Settings on Power On": Wireless LAN by Default, Off by Default, Keep Current State.
  The PT-E550W manuals describe the same settings.
- **Keep it reachable:** set Auto power off (AC) to Off and Network Settings on Power On to Wireless LAN by Default. Both are set over USB with P-touch Utility, not over Wi-Fi. If the Wi-Fi lamp is off, hold the Wireless Mode button for one second.
- **What Peel Good does:** it doesn't try to wake the printer. When the printer has both connections, it uses USB first. When only Wi-Fi is left and it doesn't answer, the job fails with "didn't answer … Its Wi-Fi may be off: check its Wi-Fi light, or connect it over USB", and nothing goes to another printer.
