# Brother P-touch models in Peel Good

Research date 2026-12-13. A model is added only when at least two independent sources agree on its tables (pins, tape widths) and commands. Every added model except the PT-P750W is marked "not tested yet" in the app.

## Sources

| Source | What it is | Models with print code |
|---|---|---|
| Brother, Raster Command Reference PT-E550W/P750W/P710BT 1.02 | the maker's manual | E550W, P750W, P710BT |
| Brother, Raster Command Reference PT-P900/P900W/P950NW/P910BT 1.02 | the maker's manual | P900, P900W, P950NW, P910BT |
| Brother, Raster Command Reference PT-H500/P700/E500 1.11 | the maker's manual | H500, P700, E500 |
| ptouch (nbuchwitz, Python, LGPL) | library | E550W, P750W, P710BT, P900 series |
| PTouchKit (realtomkwok, Swift, Apache-2.0) | library, printed on a P710BT | P710BT |
| brother_pt (treideme, Python) | library, printed on a P710BT | P710BT, E550W, P750W |
| labelprinterkit (KIT, Python) | library | P700, P750W, H500, E500, E550W |
| ptouch-print (C) and ptouch-rs (Rust) | USB tools, product ID tables | most P-touch models |
| labelyard (AGPL) | server, prints on a P750W | P750W |

Brother's manuals are read for facts only and are not committed.

## Model table

| Model | USB ID | Head | Tape | Half cut | `ESC i A` | Status code | Network | Sources that agree | In Peel Good |
|---|---|---|---|---|---|---|---|---|---|
| PT-P750W | 2062 (Editor Lite 2065) | 128 pins, 180 dpi | 3.5 to 24 mm | yes | yes | 68h | Wi-Fi, SNMP | manual, ptouch, labelprinterkit, labelyard, read on hardware | added, tested |
| PT-E550W | 2060 | 128, 180 | 3.5 to 24 mm | yes | yes | 66h | Wi-Fi, SNMP status read on one (sporqist/ptouch PR 12) | manual, ptouch, labelprinterkit; product ID in ptouch-print and ptouch-rs | added, not tested |
| PT-P710BT | 20AF | 128, 180 | 3.5 to 24 mm | no | no | 76h (PTouchKit, read on hardware) | none (Bluetooth not used) | manual, PTouchKit, brother_pt, ptouch | added, not tested |
| PT-P900 | 2083 | 560, 360 | 3.5 to 36 mm | yes | yes | 71h | none | P900 manual, ptouch | added, not tested |
| PT-P900W | 2085 | 560, 360 | 3.5 to 36 mm | yes | yes | manual says "o" (69h), which disagree | Wi-Fi | P900 manual, ptouch | added, not tested |
| PT-P950NW | 2086 | 560, 360 | 3.5 to 36 mm | yes | yes | 70h | Wi-Fi, Ethernet | P900 manual, ptouch | added, not tested |
| PT-P910BT | 20C7 | 560, 360 | 3.5 to 36 mm (no heat shrink) | yes | yes | 78h | none (Bluetooth not used) | P900 manual, ptouch | added, not tested |
| PT-P700, H500, E500 | 2061, 205E, 205F | 128, 180 | 3.5 to 24 mm | manual: no | manual: no | 67h, 64h, 65h | none | conflicting, see below | left out |
| PT-D410, D450, D460BT, D600, D610BT | various | 128, 180 | up to 24 mm | ? | ? | ? | some | ptouch-print and ptouch-rs only, with model quirks (info command, magic init) | left out |
| PT-E310BT, E510, E560BT, E720BT | 2201 to 224A | 128, 180 | up to 24 mm | ? | ? | ? | ? | ptouch-print and ptouch-rs only | left out |
| PT-P300BT (Cube) | none | | | | | | Bluetooth only | | left out: no USB or network printing |
| PT-9xxx, PT-2xxx, PT-1xxx | various | 112 to 384 | | | | | | ptouch-print only, older protocols | left out |

## Protocol differences from the PT-P750W

- **PT-E550W:** none in the manual. ptouch notes it needs compression on for cutting, which Peel Good always sends.
- **PT-P710BT:**
  - No half cut (bit 2 of `ESC i K` ignored) and no `ESC i A`; Peel Good cuts each label when half cut is chosen.
  - ptouch sends it `ESC i A` anyway. PTouchKit, which prints on one, doesn't, and that matches the manual.
  - The golden bytes for this model come from PTouchKit.
- **PT-P900 series:**
  - 560-pin head at 360 dpi, so 70 bytes a raster line, and tape up to 36 mm with its own pin table.
  - The least feed (`ESC i d`) is 1 mm (14 dots); Peel Good sends 2 mm (28 dots), as ptouch does, so labels are the same length as on the 180 dpi models.
  - The printers start in ESC/P mode; the `ESC i a 01` Peel Good sends on every page switches them to raster.
  - The SNMP status OID is not confirmed for these models; without it, network jobs are sent without a confirmation.
- **PT-H500, P700, E500:**
  - Brother's manual lists `g` (67h) for raster transfer, no half cut bit, and no `ESC i A`.
  - labelprinterkit and ptouch-print, which print on a P700, send `G` (47h), and labelprinterkit sends `ESC i A` and allows half cut.
  - With the manual and the libraries disagreeing on the commands, and no oracle that encodes what the manual says, they stay out until someone can test one.

## QL printers

Brother QL label printers (DK rolls, die-cut labels) are out of scope for now, at Davide's request.

## Tests

- Golden bytes against ptouch for the PT-P750W, PT-E550W, PT-P900, PT-P900W, PT-P950NW and PT-P910BT (`Tests/LabelKitTests/Oracle/brother_golden.py`).
- Golden bytes against PTouchKit for the PT-P710BT (`Tests/LabelKitTests/Oracle/ptouchkit`).
