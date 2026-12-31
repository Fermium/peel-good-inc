## 0.9.5

- Add file sets: files that belong together print as one job, in the order you set
- Group the pages of a set by text they share, such as an order number, so everything for one order comes out together
- Print every page once: pages that match nothing come out last, with a note
- In a watched folder, hold a file for the rest of its set for up to 3 seconds, unless you change it
- Each file in a set follows its own rule, and the rules need the same printer, size, copies and cut
- Try a set without printing: `peelgood preview --file-set set.json` with your files lists the pages in print order
- Add a set with `peelgood add-file-set set.json` while the app is open and its HTTP API is on, or over MCP; the README shows the format, and Settings has no editor for file sets
- Preview or print several files as one job over MCP

## 0.9.4

- Fix labels printed with Cover coming out zoomed, with the sides and barcodes cut off
- Switch from Cover to Fill label when Cover would cut off a barcode, with a warning
- Add Enlarge for barcodes, shown when Scaling is Cover: the maximum label zoom to line barcodes up with the printhead's dots, 5% unless you change it, per printer or per rule
- Line up the numbers in settings fields with their arrows

## 0.9.3

- Fix the code check on 9 mm Millet PNG labels: a QR that uses the unprinted tape edges as its quiet zone now scans
- Stop the false "cut off" warning on 9 mm Millet SVG labels: an SVG now prints exactly where the PDF of the same label does

## 0.9.2

- Tape label files from Millet's label editor print with their own tape width, cut and ink, with no options typed
- Options you type win over a file's settings, and a file's settings win over rules; turn them off with the Settings from file chip or `--no-file-settings`
- A file for tape that isn't loaded is refused with the tape to load, and never goes to another printer
- `peelgood info` shows the print settings a PDF, SVG or PNG carries
- Brother tape can be left uncut: `--cut none`, or Don't cut in the printer's and rule's settings

## 0.9.1

- Brother tape labels print inside the printable band
- Ink near the ends of the tape makes the label longer instead of being cut off
- Front and back print as one strip with a half cut between them
- New tape width sizes: -s 18mm and -s 9mm, each label as long as its page
- Preview and dry run work for tape that isn't loaded, such as 9 mm while 18 mm is in
- QR codes that scan no longer warn that they are too small
- Choosing the Mac's AirPrint queue for a Brother printer says to use Peel Good's own Brother printer

## 0.9.0

- Print on Brother P-touch tape printers over USB and Wi-Fi, with no driver
- Tested on the PT-P750W; the PT-E550W, PT-P710BT, PT-P900 series, PT-P700, PT-H500 and PT-E500 follow Brother's documentation or tested open source libraries and show as not yet tested
- Pick tape label sizes from the tape that is loaded; a job for other tape stops and never goes to another printer
- Choose how tape is cut, per printer or per rule: cut each label off, keep labels on one strip, or leave the last label in the printer
- Add a Brother printer in Settings, with the MCP tool, the HTTP API or `peelgood add-brother`
- Show tape labels in the printer preview the way they read on the tape
- Print a tape test label with a border, a ruler and a gray ramp
- Send jobs for one network printer one after the other

## 0.8.4

Peel Good prints on the printer you chose and never switches to another one
