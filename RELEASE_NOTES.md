## Unreleased

- Tape labels drawn on the whole tape print whole with Direct: ink outside the printable band moves into it (shrunk only when it is wider than the band), and ink in the 2 mm the printer leaves blank at each end makes the label longer (#39)
- `-s 18mm`, the tape width alone, makes each label as long as its page, so a sticker's front and back print on one strip with a half cut between them
- Preview and dry run show labels for tape that isn't loaded, such as 9 mm while 18 mm is in
- A QR code with 2-dot squares that scans no longer warns that it is too small; on tape, a code that is too small suggests a tape and length that fit, not a size in inches
- Choosing the Mac's AirPrint queue for a Brother P-touch says to print on Peel Good's own Brother printer instead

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
