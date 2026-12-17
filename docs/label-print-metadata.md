# Peel Good label metadata

Version 1.0

Namespace URI: `https://fermium.ltd.uk/ns/peelgood/label/1` (exactly so, no trailing slash)

Prefix: `lp`

A label file can say how it should print: what it goes on, how wide that is, how to cut it and how to turn greys into
dots. Peel Good reads this record from PDF, SVG and PNG files and prints the label as the file says, with no options
typed. Any print app may read it, and any label editor may write it. Peel Good owns the format; this page is its spec.

The record describes the label, not a printer. It never names a printer to use, and a reader never switches printers
because of it.

## Fields

Every field is optional, except `version`. Writers should include every field they know. Lengths are millimetres,
written as plain numbers without a unit.

| Field | Type | Values | Example | Meaning |
|---|---|---|---|---|
| `version` | string | `1.<minor>` | `1.0` | Version of this format. Readers accept any `1.x` |
| `media` | choice | `tape`, `continuous`, `die-cut` | `tape` | What the label is printed on |
| `width` | number, mm | above 0 | `18` | Tape or roll width, across the feed |
| `length` | number, mm | above 0 | `82.4` | Along the feed. Equals the page's long side |
| `band` | number, mm | above 0, at most `width` | `15.8` | Printable band across the tape that the design keeps to |
| `ends` | number, mm | 0 or more | `3` | Kept clear at each end of the label |
| `dpi` | number | above 0 | `180` | Resolution the design is aligned to (dot grid, barcode modules) |
| `heads` | list of strings | preset ids | `pt-128-180 pt-560-360` | Print heads the label was designed for. Informative |
| `cut` | choice | `half`, `full`, `chain`, `none` | `half` | Cut after each label; with several pages, between them |
| `ink` | choice | `crisp`, `auto`, `photo`, `halftone` | `crisp` | How greys print |
| `cutoff` | number, percent | 0 to 100 | `50` | Black and white cutoff for `crisp` |
| `fit` | choice | `direct` | `direct` | `direct` prints at physical size, scale 100 |
| `orientation` | choice | `along`, `across` | `along` | How the page lies on the tape (see below) |
| `colours` | string | free text | `black-on-white` | Tape and ink colours. Informative |
| `codes` | list of codes | format and text | `QRCode:https://nextlevelat.eu` | Codes on the label and their text, for the print app to read back |
| `source` | string | free text | `Millet labels; demo000u; rev 3` | Made by, template id, revision |

### Media

- `tape`: a laminated or thermal tape of fixed width and free length. The printer cuts each label to the length of its
  page.
- `continuous`: a continuous roll of paper. It prints like `tape`.
- `die-cut`: fixed-size labels on a roll. `width` and `length` are the label's size. The printer does not cut.

### Orientation

- `along`: the page is `length` × `width`. Its x axis runs along the tape, and the top of the page is the top of the
  label as read.
- `across`: the page's x axis runs across the tape. The reader prints the page as it is, without turning it.

### Codes

Each code has a format and the text it encodes. The format is a symbology name such as `QRCode`, `DataMatrix`,
`Code128` or `EAN13`. A reader that knows the format reads the code back from the label it will print and stops if
the code does not scan. A reader skips formats it does not know.

### Informative fields

`heads`, `colours` and `source` describe how the label was made. Readers may show them but do not print differently
because of them.

## How each file type carries it

All three file types carry the same fields. A file carries one record, which applies to every page of the file.

### SVG

One `lp:label` element inside the root's `<metadata>`, with one attribute per field. Lists are space separated. Each code
is written `format:text`, with the text URL-encoded (percent-encoding, UTF-8), so it holds no spaces or colons.

```xml
<svg xmlns="http://www.w3.org/2000/svg" width="82.4mm" height="18mm" viewBox="0 0 82.4 18">
  <metadata>
    <lp:label xmlns:lp="https://fermium.ltd.uk/ns/peelgood/label/1"
      lp:version="1.0" lp:media="tape" lp:width="18" lp:length="82.4" lp:band="15.8" lp:ends="3"
      lp:dpi="180" lp:heads="pt-128-180 pt-560-360" lp:cut="half" lp:ink="crisp" lp:cutoff="50"
      lp:fit="direct" lp:orientation="along" lp:colours="black-on-white"
      lp:codes="QRCode:https%3A%2F%2Fnextlevelat.eu" lp:source="Millet labels; demo000u; rev 3"/>
  </metadata>
  <!-- the label -->
</svg>
```

### PDF

Two places, holding the same record:

1. An XMP packet in the catalog's `/Metadata` stream, with the fields as properties in the `lp` namespace. This is the
   standard way to add custom metadata to a PDF, and any XMP toolkit can read it. Each field is a simple property whose
   value is written as in SVG: lists space separated, codes as `format:text` with the text URL-encoded.
2. A key `/LabelPrint` in the document information dictionary, holding the record as one JSON string (see
   [JSON form](#json-form)), for readers without XMP.

If the two differ, the XMP packet wins.

```xml
<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
<x:xmpmeta xmlns:x="adobe:ns:meta/">
  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description rdf:about="" xmlns:lp="https://fermium.ltd.uk/ns/peelgood/label/1">
      <lp:version>1.0</lp:version>
      <lp:media>tape</lp:media>
      <lp:width>18</lp:width>
      <lp:length>82.4</lp:length>
      <lp:band>15.8</lp:band>
      <lp:ends>3</lp:ends>
      <lp:dpi>180</lp:dpi>
      <lp:cut>half</lp:cut>
      <lp:ink>crisp</lp:ink>
      <lp:cutoff>50</lp:cutoff>
      <lp:fit>direct</lp:fit>
      <lp:orientation>along</lp:orientation>
      <lp:codes>QRCode:https%3A%2F%2Fnextlevelat.eu</lp:codes>
      <lp:source>Millet labels; demo000u; rev 3</lp:source>
    </rdf:Description>
  </rdf:RDF>
</x:xmpmeta>
<?xpacket end="w"?>
```

Properties may also be written as attributes of `rdf:Description` (`lp:media="tape"`), the short form XMP allows.

The information dictionary:

```
/LabelPrint ({"version":"1.0","media":"tape","width":18,"length":82.4,"cut":"half","ink":"crisp","fit":"direct","orientation":"along"})
```

### PNG

An `iTXt` chunk with the keyword `LabelPrint`, holding the record as one JSON string (see [JSON form](#json-form)),
uncompressed or compressed. The `pHYs` chunk gives the image's resolution, which should match `dpi`.

A PNG for a tape label is the printable band, 1-bit, one pixel per dot.

### JSON form

The PDF information dictionary and the PNG `iTXt` chunk hold the record as a JSON object with the same field
names, `version` included. Numbers are JSON numbers. `heads` is an array of strings. `codes` is an
array of objects with `format` and `text`, the text not URL-encoded.

```json
{
  "version": "1.0",
  "media": "tape",
  "width": 18,
  "length": 82.4,
  "band": 15.8,
  "ends": 3,
  "dpi": 180,
  "heads": ["pt-128-180", "pt-560-360"],
  "cut": "half",
  "ink": "crisp",
  "cutoff": 50,
  "fit": "direct",
  "orientation": "along",
  "colours": "black-on-white",
  "codes": [{ "format": "QRCode", "text": "https://nextlevelat.eu" }],
  "source": "Millet labels; demo000u; rev 3"
}
```

## Reading rules

- **Version.** A reader accepts any `1.x`. A record with another major version, or with no version, is ignored as a
  whole, with a note saying so.
- **Unknown fields.** A reader ignores fields it does not know. A later `1.x` may add fields; it never changes what an
  existing field means.
- **Invalid values.** A field whose value a reader cannot use (a word not in its list, a number out of range, text
  where a number goes) is ignored with a note. The other fields still apply.
- **Unreadable records.** A record that is not well-formed XML or JSON is ignored with a note. The file still prints,
  as if it had no record.
- **Case.** Field names are lowercase and case sensitive. Choice values are lowercase; readers may accept other cases.
- **Several files in one job.** All must have the same `media` and `width`. A reader refuses a job that mixes them.

## Precedence

From strongest to weakest:

1. Options typed on the command line, or given in an API request
2. The file's metadata
3. The print app's rules
4. The printer's saved settings

So `peelgood print -s 9mm label.pdf` prints on 9 mm tape whatever the file says, and the file's `cut` beats a rule's
cut. `peelgood print --no-file-settings` ignores the record.

## How Peel Good uses it

| Field | Peel Good setting |
|---|---|
| `media: tape` or `continuous` | `--size <width>mm` (the tape width alone, each label as long as its page), `--fit direct --scale 100 --crop none` |
| `media: die-cut` | `--size <width>x<length>mm`, no cut |
| `orientation: along` | Turns the page so its x axis runs along the tape |
| `orientation: across` | `--rotate none` |
| `cut` | `--cut` |
| `ink` | `--ink` |
| `cutoff` | `--cutoff` |
| `fit: direct` | `--fit direct --scale 100` |

Before printing, and in a dry run:

- If the loaded tape is not `width` wide, Peel Good refuses to print and asks you to load that tape. It does not pick
  another printer.
- If the printer's band for that tape is narrower than `band`, Peel Good warns how many mm will not print.
- If the printer's resolution is not `dpi`, a PDF or SVG still prints, with a note that barcode modules may not be whole
  dots. A PNG whose `pHYs` does not match the print head is refused at physical size.
- Each code in `codes` is read back from the label as it will print, and the job stops if one does not scan.

`peelgood info <file>` and `peelgood preview --json <file>` show the record Peel Good found, and a dry run names the
settings that came from the file. In the app, a job whose file carries a record shows a **Settings from file** chip;
turning it off makes the labels again with the app's settings and waits for **Print**. History keeps the record next to
the saved print, as `<date> <name>.label.json`.

## Versioning

This page describes version 1.0. Minor versions (`1.1`, `1.2`) only add optional fields or values, so a 1.0 reader
prints a 1.1 file correctly by ignoring what it does not know. A change that would make an old reader print a label
wrongly gets a new major version and a new namespace URI ending in `/2`.

## Minimal examples

The smallest useful record is the version, the media and the width. Everything else falls back to the print app's
settings.

SVG:

```xml
<svg xmlns="http://www.w3.org/2000/svg" width="50mm" height="12mm" viewBox="0 0 50 12">
  <metadata>
    <lp:label xmlns:lp="https://fermium.ltd.uk/ns/peelgood/label/1" lp:version="1.0" lp:media="tape" lp:width="12"/>
  </metadata>
  <text x="3" y="8" font-size="5">Hello</text>
</svg>
```

PDF, XMP in the catalog's `/Metadata` stream:

```xml
<x:xmpmeta xmlns:x="adobe:ns:meta/">
  <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
    <rdf:Description rdf:about="" xmlns:lp="https://fermium.ltd.uk/ns/peelgood/label/1"
      lp:version="1.0" lp:media="tape" lp:width="12"/>
  </rdf:RDF>
</x:xmpmeta>
```

PDF, information dictionary:

```
/LabelPrint ({"version":"1.0","media":"tape","width":12})
```

PNG, `iTXt` chunk with keyword `LabelPrint`:

```json
{"version":"1.0","media":"tape","width":12}
```

## Sample files

[`Tests/PeelGoodCoreTests/Fixtures/LabelMetadata`](../Tests/PeelGoodCoreTests/Fixtures/LabelMetadata) holds a PDF, SVG and
PNG with the full record (`tape-18mm.*`), minimal records, files without one, and records that are partial, malformed
or of an unknown major version. [`scripts/make-label-metadata-fixtures.py`](../scripts/make-label-metadata-fixtures.py)
writes them. `millet-9mm.*` are Millet's own exports of its 9 mm test strip: a 2-dot QR fills the 7.056 mm band, with
the unprinted tape edges as its quiet zone, and the PNGs hold the band alone. A writer can check its output by reading
it with `peelgood info --json`.
