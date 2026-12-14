# Supporting the Brother PT-P750W in Peel Good Inc. (USB and Wi-Fi)

Research date: 2026-12-13. Generated from `results/*.json` by `generate_report.py`.

## Contents

1. [Brother macOS CUPS driver](#brother-macos-cups-driver) - official driver | Reject: does not exist for current macOS.
2. [AirPrint and IPP Everywhere](#airprint-and-ipp-everywhere) - official driverless protocol | Optional later: worth a read-only get-printer-attributes once the firmware is updated. Not the main route.
3. [Direct raster over USB (own Swift code)](#direct-raster-over-usb-own-swift-code) - protocol | Use: recommended route for USB.
4. [Direct raster over TCP 9100 with SNMP status](#direct-raster-over-tcp-9100-with-snmp-status) - protocol | Use: recommended route for Wi-Fi.
5. [IPP Print-Job carrying raw raster](#ipp-print-job-carrying-raw-raster) - protocol | Later: try it after the 9100 path works, with one test print.
6. [PTouchKit (ptouch-swift)](#ptouchkit-ptouch-swift) - library | Use as a reference and a test oracle, not as a dependency.
7. [ptouch (nbuchwitz, Python)](#ptouch-nbuchwitz-python) - library | Reference and golden-byte oracle only.
8. [ptouch-print, ptouch-rs and ptouch-print-server](#ptouch-print-ptouch-rs-and-ptouch-print-server) - library | Reference only.
9. [brother_ql family and brother-label](#brotherql-family-and-brother-label) - library | Reject.
10. [labelprinterkit and brother_pt](#labelprinterkit-and-brotherpt) - library | Reference only.
11. [Brother Print SDK (Mobile SDK, BRLMPrinterKit)](#brother-print-sdk-mobile-sdk-brlmprinterkit) - SDK | Reject.
12. [b-PAC and P-touch Template mode](#b-pac-and-p-touch-template-mode) - SDK / printer feature | Reject.

## Brother macOS CUPS driver

### Basic info

| Field | Value |
|---|---|
| kind | official driver |
| licence | Brother proprietary |
| maintenance | Brother. Current Mac download list (macOS 12 to 26/27) offers only the Full Software Package (P-touch Editor, 2020) and P-touch Update Software 1.5.6 (firmware). |
| language | n/a |

### Technical features

| Field | Value |
|---|---|
| p750w support | No CUPS driver for current macOS. Brother's Mac page says to print with AirPrint or P-touch Editor and that no driver needs installing. Checked on this Mac: `lpinfo -m` lists no Brother PPD and /Library/Printers has no Brother folder. |
| transports | n/a |
| status readback | n/a |
| cut and media | n/a |
| two colour | n/a |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Not available, so nothing to integrate. |
| sandbox app store | n/a |
| peel good fit | Rules out a USB CUPS queue: over USB the Mac has no way to print to this model without Peel Good speaking the raster protocol itself. |

### Verdict

| Field | Value |
|---|---|
| risks | Old Brother Mac drivers (10.x era) are unsupported on macOS 15+ and would be a dead end. |
| verdict | Reject: does not exist for current macOS. |
| sources | <https://support.brother.com/g/b/downloadlist.aspx?c=us_ot&lang=en&prod=p750weus&os=10081><br><https://support.brother.com/g/b/producttop.aspx?c=us&lang=en&prod=p750weus> |

## AirPrint and IPP Everywhere

### Basic info

| Field | Value |
|---|---|
| kind | official driverless protocol |
| licence | Apple AirPrint / PWG IPP |
| maintenance | Brother lists the PT-P750W as AirPrint-compatible after a firmware update via P-touch Update Software. |
| language | n/a |

### Technical features

| Field | Value |
|---|---|
| p750w support | Supported per Brother, but this unit advertises no _ipp._tcp over Bonjour today, so its firmware is probably older or AirPrint is off. labelyard found port 631 open on its PT-P750W (firmware 1.4.0) but never tested its IPP attributes. |
| transports | Wi-Fi only (IPP over HTTP port 631). There is no IPP-over-USB on this model (its USB device ID is CMD:PT-CBP, no ippusb interface). |
| status readback | IPP printer-state and job state through CUPS; tape width would appear as the media that is ready, if the firmware reports it [uncertain]. |
| two colour | No (single-colour printer). |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Uses Peel Good's existing `lp` path. Its 4x6 eligibility filter would hide a 24 mm tape printer, so it still needs code changes. |
| sandbox app store | None beyond today's CUPS use. |
| peel good fit | Fits the CUPS model, but Apple's PDF-to-URF pipeline would scale and dither the label a second time, Peel Good can't pick half cut or chain, and the media list is unknown until the printer is updated. |

### Verdict

| Field | Value |
|---|---|
| risks | Needs a firmware update first. Media names and cut options are unknown. Brother warns that AirPrint 'may not be able to print an entire page'. A saved queue by IP would also show up over Bonjour under the same name (issue #31 path). |
| verdict | Optional later: worth a read-only get-printer-attributes once the firmware is updated. Not the main route. |
| sources | <https://support.brother.com/g/b/downloadlist.aspx?c=us_ot&lang=en&prod=p750weus&os=10081><br><https://support.brother.com/g/b/producttop.aspx?c=us&lang=en&prod=p750weus&direct=d5p2><br><https://github.com/strausmann/labelyard/issues/393> |

Uncertain (left out above):

- cut_and_media

## Direct raster over USB (own Swift code)

### Basic info

| Field | Value |
|---|---|
| kind | protocol |
| licence | Brother raster reference (free to use for your own printer; the PDF itself may not be redistributed) |
| maintenance | Brother Raster Command Reference PT-E550W/P750W/P710BT v1.02, released 08/19/2022. |
| language | Swift (to write) |

### Technical features

| Field | Value |
|---|---|
| p750w support | Yes. This is the protocol Brother documents for the model. Model code 'h' in status byte 4, USB PID 0x2062. Many open-source tools print to the P750W with it (ptouch-print, ptouch-rs, labelprinterkit, labelyard). |
| transports | USB printer class 7/1/2 with a bulk IN and a bulk OUT pipe at 64 bytes, full speed. The same interface class Peel Good already opens for Zebras through IOUSBHost. |
| status readback | Yes on USB: ESC i S returns a 32-byte block with error bits (no tape, cutter jam, cover open, overheating, wrong media), tape width in mm, media type (laminated, non-laminated, heat shrink 2:1 or 3:1), tape and text colour, and phase. The printer also sends 'printing completed' and error blocks by itself while it prints. Note: the v1.02 command table marks ESC i S as unsupported on the E550W/P750W, while the same document describes it and gives the P750W model code, so it needs one read-only check on this unit. |
| cut and media | 128-pin head at 180 dpi (360 dpi along the feed in high-resolution mode). Printable dots per tape: 3.5 mm 24, 6 mm 32, 9 mm 50, 12 mm 70, 18 mm 112, 24 mm 128 (18.1 mm printable). Heat shrink 2:1 and 3:1 tables too. Length 4.4 mm to 1 m, but at least 24.5 mm of tape always feeds out. Margin (feed) 2 to 127 mm. Auto cut (ESC i M bit 6), half cut (ESC i K bit 2), chain/no chain (bit 3), cut every N labels (ESC i A), mirror. PackBits (TIFF) compression. |
| two colour | No. Status 'number of colours' is fixed at 0. Tape and text colours are only reported, which is useful to show 'black on white 24 mm'. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Very good: about 300 lines of Swift for the encoder and status parser, mirroring ZPL.swift. The USB channel in ZebraUSB.swift already matches class 7/1/2 and filters by vendor, so it generalises to vendor 0x04f9. |
| sandbox app store | None today (the main app is not sandboxed, Developer ID). If Peel Good ever went to the App Store it would need com.apple.security.device.usb, which the Zebra path needs already. |
| peel good fit | Same shape as the Zebra path: a remembered printer with links, composed 1-bit bitmaps at the printer's dpi, and no CUPS queue. |

### Verdict

| Field | Value |
|---|---|
| risks | Editor Lite mode (green lamp) turns the printer into a USB drive with PID 0x2065: detect it and tell the user to hold the Editor Lite button. Only one client can hold the interface: P-touch Editor or another app open at the same time will block it. No commands may be sent while it prints. |
| verdict | Use: recommended route for USB. |
| sources | <https://download.brother.com/welcome/docp100064/cv_pte550wp750wp710bt_eng_raster_102.pdf><br><https://github.com/bthek1/PT-P750W_Printer><br><https://help.brother-usa.com/app/answers/detail/a_id/174681/~/printing-is-not-possible.-(usb-connection)> |

## Direct raster over TCP 9100 with SNMP status

### Basic info

| Field | Value |
|---|---|
| kind | protocol |
| licence | Brother raster reference; SNMP standard and Brother MIB |
| maintenance | Brother documents port 9100 and an SNMP status OID; labelyard has tested this on a PT-P750W in production in 2026. |
| language | Swift (to write) |

### Technical features

| Field | Value |
|---|---|
| p750w support | Yes. The unit advertises _pdl-datastream._tcp (port 9100) and _printer._tcp (LPD) over Bonjour as 'Brother PT-P750W'. |
| transports | TCP 9100 for the job; SNMP v1/v2c UDP 161 (community 'public') for status. |
| status readback | Not on 9100: Brother's network flow is send-only, and labelyard measured no answer to ESC i S within 8 s on a PT-P750W (firmware 1.4.0). Brother's own FAQ says to read status over SNMP at OID 1.3.6.1.4.1.2435.3.3.9.1.6.1.0, which returns the same 32-byte block. Also useful: hrPrinterStatus 1.3.6.1.2.1.25.3.5.1.1.1, hrPrinterDetectedErrorState, the PJL ID at 1.3.6.1.4.1.2435.2.3.9.1.1.7.0 and the label counter prtMarkerLifeCount 1.3.6.1.2.1.43.10.2.1.4.1.1, which rises by one per label and so confirms a job. |
| cut and media | As for USB: the same job bytes. |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | The socket code exists (Zebra.connect/write). SNMP needs a small hand-written BER GET over UDP (about 150 lines), with no dependency. |
| sandbox app store | Outgoing network only; the app already has it. |
| peel good fit | The same remembered printer gets a network link next to its USB link, like a Zebra with both, preferring USB when it is attached. It never switches to a different printer. |

### Verdict

| Field | Value |
|---|---|
| risks | The printer sleeps: labelyard saw PT models sleep after about 5 minutes idle, and this unit stopped answering ping 20 minutes after it was seen on Bonjour. Connect needs retries and a clear 'printer asleep or off' message. Each separate job feeds about 22.5 mm of blank tape first; batching copies into one job with half cuts gives about 5 mm. SNMP may be off on the printer (enable it on its web page). |
| verdict | Use: recommended route for Wi-Fi. |
| sources | <https://download.brother.com/welcome/docp100064/cv_pte550wp750wp710bt_eng_raster_102.pdf><br><https://support.brother.com/g/s/es/dev/en/command/faq/index.html?c=eu_ot&lang=en&navi=offall&comple=on&redirect=on><br><https://github.com/strausmann/labelyard/blob/main/docs/decisions/0040-status-sources.md><br><https://github.com/strausmann/labelyard/blob/main/docs/decisions/0062-confirmed-tape-prints.md><br><https://github.com/strausmann/labelyard/blob/main/docs/learnings/print-feasibility.md><br><https://github.com/sporqist/ptouch/pull/12><br><https://github.com/mattj23/BrotherRaster> |

## IPP Print-Job carrying raw raster

### Basic info

| Field | Value |
|---|---|
| kind | protocol |
| licence | PWG IPP |
| maintenance | Measured by labelyard (issue #393) on a QL-820NWB; on its PT-P750W port 631 was open but not tested. |
| language | Swift (Peel Good already has an IPP client and server for its virtual printer) |

### Technical features

| Field | Value |
|---|---|
| transports | IPP on port 631, document-format application/octet-stream. |
| status readback | On the QL-820NWB: job state completed and job-impressions-completed, which is better than 9100. Not proven on the P750W. |
| cut and media | Same raster bytes, so the same cut control. |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Good: reuses Sources/PeelGoodApp/Printer/IPP.swift encoding. |
| sandbox app store | None. |
| peel good fit | An optional transport for the network link once the firmware exposes IPP. |

### Verdict

| Field | Value |
|---|---|
| risks | Unknown on this model and firmware; would need a test print to confirm. |
| verdict | Later: try it after the 9100 path works, with one test print. |
| sources | <https://github.com/strausmann/labelyard/issues/393><br><https://github.com/strausmann/labelyard/blob/main/docs/decisions/0062-confirmed-tape-prints.md> |

Uncertain (left out above):

- p750w_support

## PTouchKit (ptouch-swift)

### Basic info

| Field | Value |
|---|---|
| kind | library |
| licence | Apache-2.0 |
| maintenance | realtomkwok, created 2026-11-19, last push 2026-11-28, 0 stars, marked work in progress. |
| language | Swift 6, macOS 15 / iOS 18, Foundation only |

### Technical features

| Field | Value |
|---|---|
| p750w support | Claims the E550W/P750W as siblings; hardware-tested only on a PT-P710BT. |
| transports | IOUSBHost USB, IOBluetooth RFCOMM, iOS ExternalAccessory; no TCP or SNMP. |
| status readback | Parses the 32-byte status block. |
| cut and media | Model and tape tables, encoder byte-for-byte equal to the Python ptouch library on 22 golden jobs, optional pre-cut. |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | The best language and platform fit, and Apache-2.0 is compatible. |
| sandbox app store | Its USB transport needs no entitlement outside the sandbox. |
| peel good fit | Its encoder could be used, but Peel Good owns its transports and status handling (Zebra.Channel), and the P710BT differs from the P750W (no half cut, no ESC i A, no Template mode). |

### Verdict

| Field | Value |
|---|---|
| risks | Three weeks old, one author, no P750W hardware test; a dependency Peel Good would have to track. |
| verdict | Use as a reference and a test oracle, not as a dependency. |
| sources | <https://github.com/realtomkwok/ptouch-swift> |

## ptouch (nbuchwitz, Python)

### Basic info

| Field | Value |
|---|---|
| kind | library |
| licence | LGPL-2.1 |
| maintenance | nbuchwitz, last push 2026-06-13, 32 stars, on PyPI with docs. |
| language | Python 3.11+, Pillow, pyusb |

### Technical features

| Field | Value |
|---|---|
| p750w support | Listed, but its PTP750W class sets USB_PRODUCT_ID 0x2065, which is the Editor Lite mass-storage ID, not 0x2062. So the USB path for this model is likely untested. labelyard prints to a P750W through it over TCP. |
| transports | USB (pyusb) and TCP 9100. |
| status readback | Write only: it never reads status back. |
| cut and media | Half cut between labels in print_multi, high resolution, heat shrink, TIFF compression. Chain printing is hard-coded off (issue #20). |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Poor as a dependency (Python runtime). Good as a byte-level test oracle. |
| sandbox app store | n/a |
| peel good fit | Reference only. |

### Verdict

| Field | Value |
|---|---|
| risks | LGPL, so don't copy code into Peel Good; the PID bug shows thin P750W testing. |
| verdict | Reference and golden-byte oracle only. |
| sources | <https://github.com/nbuchwitz/ptouch><br><https://ptouch.readthedocs.io/en/latest/userguide.html> |

## ptouch-print, ptouch-rs and ptouch-print-server

### Basic info

| Field | Value |
|---|---|
| kind | library |
| licence | ptouch-print GPL (not stated in the README), ptouch-rs GPL-3.0, ptouch-print-server GPL (derived) |
| maintenance | ptouch-print: Dominic Radermacher, self-hosted git, little time for reviews. ptouch-rs: vowstar, pushed 2026-12-13, 39 stars, macOS ARM64 app. ptouch-print-server: PAPPL-based, created 2026. |
| language | C, Rust, C |

### Technical features

| Field | Value |
|---|---|
| p750w support | ptouch-print and ptouch-rs list the PT-P750W. ptouch-print-server only recognises it (04f9:2062 and the PLite 04f9:2065) and does not print to it. |
| transports | libusb USB only. |
| status readback | Yes over USB (they read the status block to find the tape width). |
| cut and media | Tape widths 3.5 to 24 mm (36 mm on other models), cut options. |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Poor: GPL code can't go into Peel Good, and libusb would duplicate the IOUSBHost path it has. |
| sandbox app store | n/a |
| peel good fit | Useful to compare bytes and behaviour. The PAPPL server shows the 'printer behind an IPP Everywhere front' idea that Peel Good's virtual printer already has. |

### Verdict

| Field | Value |
|---|---|
| risks | GPL. |
| verdict | Reference only. |
| sources | <https://git.familie-radermacher.ch/linux/ptouch-print.git><br><https://github.com/vowstar/ptouch-rs><br><https://github.com/pfa230/ptouch-print-server> |

## brother_ql family and brother-label

### Basic info

| Field | Value |
|---|---|
| kind | library |
| licence | GPL-3.0 |
| maintenance | pklaus/brother_ql (727 stars, pushed 2026-01) is QL only. brother_ql-inventree had PT models and is archived. brother_ql_next (pushed 2026-05) has no P-touch support yet (issue #18). brother-label on PyPI is an alpha that lists the PT-P750W as supported. |
| language | Python |

### Technical features

| Field | Value |
|---|---|
| p750w support | Only in the archived inventree fork and the brother-label alpha. |
| transports | USB, TCP 9100; the network backend does not read back. |
| status readback | USB only. |
| cut and media | QL-centred label tables, with TZe 24 mm in the forks. |
| two colour | Supports red/black on the QL-800 series, not relevant to this model. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Poor. |
| sandbox app store | n/a |
| peel good fit | Not needed: the PT path is covered by the Brother PT reference. |

### Verdict

| Field | Value |
|---|---|
| risks | GPL, QL-focused, PT support fragmented and archived. |
| verdict | Reject. |
| sources | <https://github.com/pklaus/brother_ql><br><https://github.com/LunarEclipse363/brother_ql_next/issues/18><br><https://pypi.org/project/brother-label/> |

## labelprinterkit and brother_pt

### Basic info

| Field | Value |
|---|---|
| kind | library |
| licence | Apache-2.0 (both) |
| maintenance | labelprinterkit (KIT): last push 2024-08. brother_pt: pushed 2026-12, 35 stars, author tests on a P710BT only. |
| language | Python |

### Technical features

| Field | Value |
|---|---|
| p750w support | labelprinterkit lists the P750W as supported; brother_pt lists it as untested. |
| transports | labelprinterkit: USB, Bluetooth serial, TCP. brother_pt: USB. |
| status readback | USB. |
| cut and media | Basic cut options. |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | Poor (Python). |
| sandbox app store | n/a |
| peel good fit | Reference only. |

### Verdict

| Field | Value |
|---|---|
| risks | Little maintenance (labelprinterkit). |
| verdict | Reference only. |
| sources | <https://github.com/ogelpre/labelprinterkit><br><https://github.com/treideme/brother_pt> |

## Brother Print SDK (Mobile SDK, BRLMPrinterKit)

### Basic info

| Field | Value |
|---|---|
| kind | SDK |
| licence | Brother proprietary, closed source |
| maintenance | Brother, iOS SDK 4.13.2 (adds PT-P750Wc); iOS 14+. Third-party SwiftPM wrapper envoy/BRLMPrinterKit. |
| language | Objective-C XCFramework |

### Technical features

| Field | Value |
|---|---|
| p750w support | Yes on iOS and Android (since SDK 3.0.6). No macOS SDK; Brother lists SDK support for this model as Android and iOS only. |
| transports | Wi-Fi, Bluetooth, (MFi) on iOS. |
| status readback | Yes through the SDK. |
| cut and media | Yes through the SDK's print settings. |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| sandbox app store | Would add a closed binary and Brother's licence terms. |
| peel good fit | Does not fit an AppKit Mac app. |

### Verdict

| Field | Value |
|---|---|
| risks | Closed source, no macOS, licence terms. |
| verdict | Reject. |
| sources | <https://support.brother.com/g/s/es/htmldoc/mobilesdk/about/release-notes-ios.html><br><https://support.brother.com/g/s/es/dev/en/mobilesdk/model/index.html?c=eu_ot&lang=en&navi=offall&comple=on&redirect=on><br><https://github.com/envoy/BRLMPrinterKit> |

Uncertain (left out above):

- swift_macos_fit

## b-PAC and P-touch Template mode

### Basic info

| Field | Value |
|---|---|
| kind | SDK / printer feature |
| licence | Brother proprietary |
| maintenance | b-PAC is a Windows COM component. Templates are made in P-touch Editor and sent to the printer with P-touch Transfer Manager, which is Windows-only. |
| language | Windows COM |

### Technical features

| Field | Value |
|---|---|
| transports | Windows driver; templates over USB. |
| status readback | n/a |
| cut and media | Set in the template. |
| two colour | No. |

### Integration

| Field | Value |
|---|---|
| swift macos fit | None: Windows only, and templates fill fixed layouts with text, whereas Peel Good prints arbitrary documents as bitmaps. |
| sandbox app store | n/a |
| peel good fit | Does not fit. |

### Verdict

| Field | Value |
|---|---|
| risks | Windows only. |
| verdict | Reject. |
| sources | <https://atyourside.brother.co.uk/developer-centre/developer-resources><br><https://support.brother.com/g/s/es/dev/en/print/template/index.html?c=eu_ot&lang=en&navi=offall&comple=on&redirect=on><br><https://download.brother.com/welcome/docp100064/cv_pte550wp750wp710bt_eng_raster_102.pdf> |

Uncertain (left out above):

- p750w_support
