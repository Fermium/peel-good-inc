<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo-dark.png">
    <img src="docs/brand/logo-light.png" width="420" alt="Peel Good Inc.">
  </picture>
</p>

A small, simple, delightful Mac menu bar app that prints your labels instantly. Drop a PDF/PNG/SVG/etc in the top bar or use the rules to automatically print from a watched folder and route to any printer, including Zebra printers.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/popover-review-dark.png">
    <img src="docs/screenshots/popover-review-light.png" width="340" alt="The preview popover: a 4 × 6 shipping label with Size, Fit and Ink controls and a Print button">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/popover-dropzones-dark.png">
    <img src="docs/screenshots/popover-dropzones-light.png" width="330" alt="Printer tiles shown while dragging: a label printer and a color printer">
  </picture>
</p>

## Features

- Finds barcodes, QR codes and DataMatrix codes and lines them up with the exact dots in your printhead.
- Extensive rule system to automatically identify documents and send them to the right printer.
- MCP Server to use the printer through AI clients as well as use AI to automatically configure and test the app.
- Common label sizes: 4 × 6, 4 × 8, 4 × 4, 4 × 3, 4 × 2, 3 × 5, 3 × 3, 3 × 2, 2.5 × 1.5, 2.25 × 2.25, 2.25 × 1.25 and 2 × 2 in, metric rolls such as 100 × 150 mm, and custom sizes.
- Prints to Zebra printers on USB or your network in ZPL, no driver needed.
- Prints to Brother P-touch tape printers (PT-P750W and more) on USB or your network, no driver needed.
- Watches a folder for new files.
- Prints from S3 buckets, HTTPS URLs and Server-Sent Events streams, optionally using end-to-end encryption.
- After printing it can tag the file in Finder, rename it, move it or put it in the Trash, so you always know which labels are done.
- Native Mac app: Print dialog, Share menu, Services, Open With, the clipboard and the menu bar.
- Thermal printers only print black and white, and most documents aren't made for that. *Peel Good Inc.* converts them using multiple algorithms (sharp, dithering, halftone).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-printers-dark.png">
    <img src="docs/screenshots/settings-printers-light.png" width="560" alt="Printers settings: label size, scaling, ink mode, threshold and a test label preview">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/ink-modes-dark.png">
    <img src="docs/screenshots/ink-modes-light.png" width="640" alt="The Ink Modes window comparing a sample label in each ink mode">
  </picture>
</p>

## Rules

A rule is one sentence: when a file matches these conditions, print it on this printer at this size. Rules are checked from the top; the first match wins. Anything else goes to the default printer.

Conditions: source website, file name, file type, folder, origin (drop, clipboard, Finder, watched folder, remote source, the Peel Good Inc. printer, another app), page size, number of pages, codes on the page, code text.

A rule sets the printer, label size, scaling, ink, copies, whether to print, preview or ask first, and a Finder tag after printing.

### Scaling: Fill label, Fit page, Direct or Cover

| Scaling | `fit` value | What it does |
|---|---|---|
| **Fill label** (default) | `fill` | Trims white margins and enlarges (or shrinks) the label until it touches the edges. With a printer nudge, the ink stays on the label after the shift; only white padding may run off. |
| **Fit page** | `fit-page` | The whole page as designed: no trim, turned only when it has to be, never enlarged, shrunk only as far as the whole page (and the printer's nudge) needs to fit. For labels whose margins matter. |
| **Direct** | `direct` + `scale` | True 1:1: 1 mm on the page is 1 mm on the label (PDFs by their page size, images by their DPI, 72 dpi when an image has none). No trim, no auto-scaling, centred, turned only when the page's orientation doesn't match the label's (`rotate=none` keeps it as drawn). Whatever falls off the label is clipped, and the job says by how much, for example "clipped 3.0 mm left/right". `scale` (default 100 %) nudges it on purpose: 95 or 105. |
| **Cover** | `cover` | Trims white margins and covers the whole label; what overflows is cut off. A page that would lose a barcode prints as Fill label. |

The scaling and scale used are the first of these that gives one: the `fit` and `scale` sent to `print_label` / `preview_label` (MCP), the HTTP API or `peelgood --fit … --scale …`; the matching rule's Scaling and Scale; the printer's in Settings → Printers. The preview is the label exactly as it prints, nudge and clipping included, and every job reports each label's `fit`, `trimmed`, `scalePercent`, `rotated`, `clippedMM` (when something is cut) and a one-line `placement`.

**Barcodes and the dot grid.** By default the label is sized so the main barcode's bars are whole printer dots, and lined up with them. Snapping never makes the label more than 5 % smaller than it would be without it: when the nearest whole dot is further away, it snaps up instead if that still fits, or leaves the size alone (the preview still checks that the code scans). In Cover the maximum label zoom to line barcodes up with the printhead's dots is 5 %; change it with Enlarge for barcodes, next to Scaling in the printer's settings and in a rule (`coverGrowth` over MCP). Turn it off for one job with `snap=false` (MCP, HTTP API) or `peelgood --no-snap`, or for a rule with its "Snap barcodes to the printer's dots" switch (`"snap": false` in the rule's outcome). The call's choice wins over the rule's.

Up to 0.5.4 the two choices were called Fit (now **Fill label**) and Fill (now **Cover**). `fit` still works as a value and means Fill label. Saved printer settings and rules from 0.5.4 are moved to the new names the first time they're read, so they print exactly as before: a rule that said Fill now says Cover.

Templates for Amazon returns, Royal Mail Click & Drop and shipping labels on Letter pages. Test a File in Settings → Rules shows which rule a file matches without printing.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-rules-dark.png">
    <img src="docs/screenshots/settings-rules-light.png" width="560" alt="The Rules tab in Settings, with rules for Royal Mail, Amazon returns and photos">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-rule-editor-dark.png">
    <img src="docs/screenshots/settings-rule-editor-light.png" width="500" alt="The rule editor: conditions on QR code and code text, then printer, size, scaling, ink and Finder tag">
  </picture>
</p>

### File sets: print several files order by order

Some shops download a day's orders as separate files, one with every packing note, one with every label. A file set tells *Peel Good Inc.* which files belong together, and it prints them page by page: the first order's note, its label, its customs form, then the next order.

```json
{
  "name": "Orders",
  "files": "^(batch-[0-9]+)-(note|label|form)\\.pdf$",
  "order": ["note", "label", "form"],
  "keys": ["Order #([0-9]+)", "Tracking: ([A-Z0-9 ]+)"],
  "wait": 3
}
```

- `files` is a regular expression for the file name. The first group is what the files of one set share, the second says which file it is.
- `order` lists the second groups in the order they print. Files can be missing: not every batch has customs forms.
- `keys` are regular expressions for the text on a page, each with a group. Pages where the same key finds the same value print together. Here the order number links a note to its label, and the tracking number links the label to its form.
- `wait` is how many seconds a watched folder holds a file for the others, 1 to 60.

Every page prints once. Pages that match nothing print last, and a page with no key text stays with the page before it; the preview says so in both cases. Each file follows its own rule, and the rules need the same printer, size, copies and cut.

Try a set, check the order it lists, then save it. Saving needs the app running with its HTTP API on:

```sh
peelgood preview batch-7-*.pdf --file-set orders.json
peelgood add-file-set orders.json
```

`peelgood file-sets` lists them and `peelgood remove-file-set Orders` deletes one. The MCP tools `save_file_set`, `list_file_sets` and `delete_file_set` and the HTTP API's `/v1/file-sets` do the same. They're saved in `rules.json` next to the rules. Version 0.9.3 and earlier ignore them, and drop them if you edit a rule there.

[examples/file-sets/channelshipper.json](examples/file-sets/channelshipper.json) is a set for ChannelShipper's bulk download.

## Zebra printers

macOS ships drivers for Zebra printers through CUPS, but they suffer from long-documented bugs and limitations in the way they render labels ([apple/cups#5092](https://github.com/apple/cups/issues/5092), [apple/cups#6113](https://github.com/apple/cups/issues/6113)), which make them close to unusable for barcodes. *Peel Good Inc.* skips them and sends each label to the printer as ZPL, dot for dot, over USB or the network.

When it starts, *Peel Good Inc.* looks for Zebra printers on USB and your network. Deny the permission pop-up to block the network search. A printer on both shows up once, and you choose which connection to use first. Printers can also be added by address, and Settings → Printers has options such as:

- label size, scaling and ink
- a position offset, which can be moved onto the printer to be used by every app
- the printer's own darkness, speed, media and print mode
- darkness and speed for *Peel Good Inc.*'s labels, also over MCP and `--darkness`, `--print-speed`. Applied while printing, then reset. Not saved to the printer.
- live status: head open, out of labels, paused

Tested on a Zebra GX420t.

## Brother P-touch tape printers

macOS has no driver for Brother's P-touch tape printers. *Peel Good Inc.* sends them Brother's own raster commands over USB, or over Wi-Fi to port 9100 with SNMP for status. A printer on both shows up once, matched by serial number.

- Sizes follow the tape that's loaded, such as 24 × 50 mm; another tape width is refused, and the job never goes to another printer.
- `-s 18mm` (the tape width alone) makes each label as long as its page, so stickers of different lengths print as one strip with half cuts between them: `peelgood print -p Brother_D5G936714 -s 18mm --fit direct --crop none --ink crisp --cut half front.pdf back.pdf`.
- With Direct, a design drawn on the whole tape keeps its ink: ink outside the band the head prints (15.8 mm of 18 mm tape, 7.1 mm of 9 mm) moves into it, and only ink wider than the band is shrunk; ink within 2 mm of an end, which the printer leaves blank, makes the label that much longer.
- A preview or dry run can show a label on tape that isn't loaded, such as 9 mm while 18 mm is in; printing it needs that tape.
- Print on the Brother printer Peel Good adds, not the Mac's AirPrint queue for it (`Brother_PT_P750W`): AirPrint dithers the label again, adds its own margins and can't half cut, and Peel Good says so when it's chosen.
- Cutting per printer or rule: cut each label off, keep labels on one strip with peel lines between them, leave the last label in the printer so the next job doesn't waste blank tape, or don't cut at all.
- Files that carry their own print settings ([Peel Good label metadata](docs/label-print-metadata.md), as Millet's tape labels do) print with no options: `peelgood print -p Brother_D5G936714 front.pdf back.pdf`. Options you type win over the file, and the file wins over rules. `peelgood info file.pdf` shows what a file carries, and `--no-file-settings` ignores it.
- Add one in Settings → Printers → Add Brother Printer, with the MCP tool `add_brother_printer`, `POST /v1/printers/brother`, or `peelgood add-brother usb` (or an address). Remove it the same way.
- To keep it reachable on Wi-Fi, set Auto power off to Off in Brother's P-touch Utility; it can't be woken over the network.

Tested on a PT-P750W. The PT-E550W, P710BT, P900 series, P700, H500 and E500 follow Brother's documentation or tested open source libraries and are marked not tested yet ([details](docs/research/brother-pt-p750w/MODELS.md)).

## Install

```sh
brew trust fermium/tap
brew install --cask fermium/tap/peel-good-inc
```

Or download the DMG from [Releases](https://github.com/fermium/peel-good-inc/releases).

Releases are signed with the Developer ID and notarised by Apple, so they open without a warning. See [RELEASING.md](RELEASING.md).

Needs macOS 15 or later. Tested on a MUNBYN ITPP941AP; it should work with any label printer macOS can print to over AirPrint or a CUPS driver.

Keep in mind that CUPS drivers for thermal printers are utterly broken on the Mac.

## Remote print jobs

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-remote-orders-dark.png">
    <img src="docs/screenshots/settings-remote-orders-light.png" width="560" alt="Remote settings: watched sources, status, and print jobs waiting for review">
  </picture>
</p>

Peel Good pulls print jobs from HTTPS feeds, Server-Sent Events streams, and S3-compatible object stores (Amazon S3, Cloudflare R2, Backblaze B2, MinIO). Every connection goes outbound from your Mac; nothing listens on the public internet, and no incoming firewall ports need opening.

Incoming jobs go through your rules, and Peel Good asks first until a rule says Print. It never prints a job twice by itself: if a print is interrupted, the label waits for you. [Full guide](docs/REMOTE-SOURCES.md).

Your bucket or URL doesn't have to see your labels. Turn on encryption for a source and it only ever holds ciphertext: Peel Good decrypts on your Mac, and refuses any file your sender didn't encrypt.

## Privacy

No ads, no tracking, no analytics. Your labels stay on your Mac. Remote sources can be [end-to-end encrypted](docs/REMOTE-SOURCES.md#end-to-end-encryption-optional), so a relay or bucket only holds ciphertext. A remote source you add, and any download host you list, can see your Mac's IP address and when Peel Good connects. If you turn on "Report each job's result to this URL", Peel Good posts each job's ID, outcome, label count and time to an address under that URL.

The HTTP API and MCP server are off by default. When on, they accept connections only from your own Mac, and require the token for everything except the docs page and OpenAPI file.

## HTTP API and MCP

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-api-dark.png">
    <img src="docs/screenshots/settings-api-light.png" width="500" alt="API settings: MCP server and its permissions, and the HTTP API">
  </picture>
</p>

Turn either on in Settings → API. Both listen on 127.0.0.1:47311 and use the token in `~/Library/Application Support/Peel Good/token`.

Jobs follow your rules, same as dropping a file in the top bar.

HTTP: upload a file, it prints. Docs at http://127.0.0.1:47311/.

```sh
curl -H "Authorization: Bearer $(cat ~/Library/Application\ Support/Peel\ Good/token)" \
  -F file=@label.pdf http://127.0.0.1:47311/v1/print
```

MCP: printers, sizes, preview, print, jobs, settings and rules. Reading local files and changing settings each have their own switch. "Let MCP change settings" is Off, For 45 Minutes or Always: For 45 Minutes turns itself off when the time is up, also across a relaunch. `get_settings` shows which (`api.mcpSettingsGrant`, `mcpSettingsUntil`, and `mcpSettingsEnded` when it last ran out), and a refused tool says when the 45 minutes ended.

```sh
claude mcp add --transport http peel-good http://127.0.0.1:47311/mcp \
  --header "Authorization: Bearer $(cat ~/Library/Application\ Support/Peel\ Good/token)"
```

For Claude Desktop, copy the config from Settings → API.

## Command line

```
peelgood print [options] file...
peelgood preview [options] file...
peelgood info file...
peelgood doctor
peelgood help [command]
```

```
print      Print to the default label printer.
preview    Write the label PDF and PNGs. Nothing is printed.
info       Show the print settings saved in files.
doctor     Check printers, CUPS and the app.
help       Show options for a command.

--size WxH     Label size in inches or mm, e.g. 4x6 or 100x150mm.
--dry-run      Show what would be sent. Nothing is printed.
--json         Machine-readable output.
```

Uses the app's printers, settings and rules. Installed by Homebrew with its man page and completions, or from Settings → CLI. See `man peelgood`.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-cli-dark.png">
    <img src="docs/screenshots/settings-cli-light.png" width="500" alt="CLI settings: install status for peelgood and the built-in manual">
  </picture>
</p>

## Build from source

```bash
swift build
swift test
./scripts/make-app.sh
open "build/Peel Good Inc.app"
```

Demo video clips (2560 × 1600, 60 fps H.264) are rendered offscreen from the app's own views with a made-up sample label: no screen capture, nothing shown, nothing printed. `DEMO_CLOSEUP=1` adds a close-up of each clip.

```bash
DEMO_CLOSEUP=1 scripts/render-demo.sh clips
```

## License

MIT © 2026 Fermium Ltd. The name is a nod to Gorillaz.
