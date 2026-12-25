<p align="center">
  <img src="docs/icon.png" width="128" alt="PDF Inspector icon">
</p>

<h1 align="center">PDF Inspector</h1>

<p align="center">
  <strong>Everything around your PDF, in one native Mac app.</strong><br>
  See and edit every metadata field and every date. Sign, verify and timestamp. Strip what you never meant to share.
</p>

<p align="center">
  <a href="https://github.com/beltromatti/pdf-inspector/releases/latest"><img src="https://img.shields.io/github/v/release/beltromatti/pdf-inspector?label=download&color=2f6bff" alt="Latest release"></a>
  <a href="https://github.com/beltromatti/pdf-inspector/actions/workflows/release.yml"><img src="https://img.shields.io/github/actions/workflow/status/beltromatti/pdf-inspector/release.yml?label=signed%20build" alt="Release workflow status"></a>
  <img src="https://img.shields.io/badge/macOS-26%2B-111111?logo=apple&logoColor=white" alt="macOS 26 or later">
  <img src="https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white" alt="Swift 6.2">
  <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20Liquid%20Glass-5ac8fa" alt="SwiftUI and Liquid Glass">
  <img src="https://img.shields.io/badge/dependencies-none-19c37d" alt="No dependencies">
  <img src="https://img.shields.io/badge/languages-English%20%7C%20Italiano-8e8e93" alt="English and Italian">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="Apache 2.0 license"></a>
</p>

<p align="center">
  <a href="https://pdfinspector.noesisai.it"><strong>pdfinspector.noesisai.it</strong></a>
</p>

<p align="center">
  <a href="#download">Download</a> ·
  <a href="#what-you-can-do">Features</a> ·
  <a href="#careful-with-your-files">Safety</a> ·
  <a href="#build-it-yourself">Build</a> ·
  <a href="#good-to-know">Limits</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/overview-dark.webp">
  <img src="docs/overview-light.webp" alt="Overview of a PDF with its title, author, warnings and key facts">
</picture>

Most PDF apps care about the pages. This one cares about everything else.

A PDF carries far more than what you see on screen: who wrote it and when, which app made it, who signed it, what changed since, which scripts run when it opens, sometimes even where a photo was taken. PDF Inspector puts all of it in front of you, lets you change it, and saves it back without touching the way your pages look.

Drop a file on the window and start editing.

## What you can do

### Edit every field

Title, author, subject, keywords, producer, plus any custom field you like. A PDF stores this information in two places, the Info dictionary and the XMP packet, and other tools often update only one. PDF Inspector writes both and tells you when they disagree.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/info-dark.webp">
  <img src="docs/info-light.webp" alt="Editing the title and authors, with the floating save bar showing two changes">
</picture>

### Fix every date, down to the second

Document dates, XMP history, attachments, and the file dates Finder shows. They all live on one page, with seconds and time zones. Change one, shift it by a few hours, copy it from another, or set them all at once.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/dates-dark.webp">
  <img src="docs/dates-light.webp" alt="All the dates of a document on one page">
</picture>

### Sign, verify, timestamp

Sign with a keychain certificate or a `.p12` file, or create your own certificate on the spot. Drag the stamp where you want it. Then see at a glance whether a signature holds, how much of the file it covers, and exactly what was added after signing.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/sign-dark.webp">
  <img src="docs/sign-light.webp" alt="Placing a visible signature stamp on the first page">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/signatures-dark.webp">
  <img src="docs/signatures-light.webp" alt="A signature and a timestamp with their status and coverage">
</picture>

- PAdES signatures inside the PDF, or CAdES `.p7m` envelopes
- RFC 3161 timestamps from DigiCert, Sectigo or any server you choose
- Long-term validation, with revocation evidence embedded in the file
- Certification that limits what others may change
- Online checks against OCSP, CRL and the official EU trusted lists for eIDAS
- Opens `.p7m` files directly and gives you back the PDF inside

### Clean up before you share

One screen shows the things people forget: author names, download addresses, GPS coordinates inside photos, comment authors, hidden scripts, leftovers from the app that made the file. Remove what you want, or everything at once. Photos are cleaned without recompressing them.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/privacy-dark.webp">
  <img src="docs/privacy-light.webp" alt="Choosing which hidden data to remove">
</picture>

### Look under the hood

Browse previous versions still stored in the file and extract any of them. Or open the structure explorer and edit any internal object as text.

<table>
  <tr>
    <td width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/revisions-dark.webp">
        <img src="docs/revisions-light.webp" alt="Timeline of the revisions stored in a file">
      </picture>
    </td>
    <td width="50%">
      <picture>
        <source media="(prefers-color-scheme: dark)" srcset="docs/structure-dark.webp">
        <img src="docs/structure-light.webp" alt="Structure explorer showing the document catalog">
      </picture>
    </td>
  </tr>
</table>

### And the rest

| Area | What is in there |
| --- | --- |
| **XMP** | Every property, nested ones included, or the raw XML |
| **File on disk** | Name, Finder tags, comment, where it came from, extended attributes, checksums |
| **Opening** | Language, PDF version, initial view, print defaults, document IDs |
| **Pages** | Page numbering, rotation, crop and trim boxes |
| **Attachments** | Add, extract, preview and describe embedded files |
| **Protection** | Passwords and permissions, up to 256-bit AES |
| **Search** | One field that looks through all the metadata at once |
| **Transfer** | Copy metadata from another PDF, export to JSON or XMP |

## Careful with your files

- **Signed documents stay signed.** Edits are appended, so existing signatures remain valid. If a change would break one, the app asks first.
- **Old values are really gone.** Unsigned documents are rewritten from scratch, so previous metadata cannot be recovered from the file.
- **Checked before replacing.** Every result is reopened and checked before it takes the place of your original.
- **What you see is what gets saved.** The app does not slip in a new modification date or its own name as producer.
- **Private by default.** Nothing leaves your Mac. The app goes online only for timestamps, online verification, long-term validation, or EU lists if you turn them on.

## Download

[Download PDF Inspector](https://pdfinspector.noesisai.it/download), open the disk image and drag the app into Applications. It needs macOS 26 or later. Older versions are on the [releases page](https://github.com/beltromatti/pdf-inspector/releases).

The app is signed with a Developer ID and notarized by Apple, so it opens without security warnings.

The interface is in English by default. You can switch to Italian in **Settings > Language**.

## Build it yourself

You need Xcode 26. There is nothing else to install.

```sh
git clone https://github.com/beltromatti/pdf-inspector.git
cd pdf-inspector
./build.sh --install
```

Leave out `--install` to keep the app in `build/`, or use `--dmg` to pack a disk image. Local builds are signed ad hoc and run on your own Mac. You can also open `PDFInspector.xcodeproj` and press Run.

## How it works

The PDF engine is written from scratch in Swift, because the system frameworks cannot edit most of this data or append to a signed file. It lives in its own package, separate from the interface.

| Path | Contents |
| --- | --- |
| `PDFCore/` | PDF parser and writer, encryption, XMP, X.509 certificates, CMS signatures, timestamps |
| `App/` | The SwiftUI interface |
| `Config/` | App settings and file types |

Run the tests with:

```sh
cd PDFCore && swift test
```

They cover editing in both save modes, every supported cipher, signing, tampering, damaged files and random input. When `pdfsig`, `pdfinfo` and `openssl` are installed, signatures and metadata are checked against those too. A few extras are opt-in:

| Variable | What it does |
| --- | --- |
| `PDFCORE_NET=1` | Uses real timestamp servers and EU trusted lists |
| `PDFCORE_CORPUS=list.txt` | Rewrites every PDF in the list and compares pages and text |
| `PDFCORE_DEMO=1` | Creates the sample documents shown above |
| `PDFCORE_OUT=folder` | Keeps the files the tests produce |

### Releasing

Set the new version in the Xcode project, then push an annotated tag with the same number. The tag message becomes the release notes.

```sh
git tag -a v1.0.1 -m "What changed"
git push origin v1.0.1
```

The [release workflow](.github/workflows/release.yml) runs the tests, signs the app, has Apple notarize it, checks it the way Gatekeeper does and publishes the disk image. Its credentials live in encrypted GitHub secrets that only version tags can use.

## Good to know

- A self-signed certificate proves that a document was not altered. It does not prove who you are, and it is not a qualified signature.
- Smart cards and tokens appear only if their maker provides a CryptoTokenKit driver. I have not been able to test them yet, so reports are welcome.
- EU trusted lists are downloaded over HTTPS from the official sites. Their own XML signatures are not checked.
- PDFs encrypted with a certificate instead of a password are not supported.
- The app is a universal binary, but I have only tested it on Apple silicon.

Found a PDF that misbehaves? [Open an issue](https://github.com/beltromatti/pdf-inspector/issues) and, if you can, attach the file.

## License

[Apache 2.0](LICENSE)
