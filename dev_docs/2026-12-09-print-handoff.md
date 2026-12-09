# Print-ready output: handoff (2026-12-09)

Where the work towards a printer-ready book stands, what was decided and why,
and what to do next. Written at the end of a long session; everything below
is committed on `main` and pushed unless it says otherwise.

The goal: a book made here can be uploaded to Amazon KDP as a paperback
(interior PDF + cover PDF), and later as an EPUB. The starting point was a
vendor tutorial (booknova.ai/kdp-print-ready-pdf); the numbers in the code
come from KDP's own help pages, fetched 2026-12-09, not from the tutorial.

## What exists now

| Piece | Commit | Where |
|---|---|---|
| Gallery page design: title switch, frame size and position, caption controls | `1a3c94e`, `48694b8` | `galleries.ex`, `typst/document.ex`, `web/gallery_live.ex` |
| Full-page gallery plates | `145841a` | `Galleries.drawn/1`, `pkb-full-page` |
| Bleed in the generated PDF | `2a3e215` | `Document.source/4` `bleed: true`, asked for only by `Pages.pdf/2` |
| "For a printer" switch: no bookmarks, links or transparency | `08f403d` | `"print"` in `Formats`, `flat/1` in `typst/document.ex`, `opaque.ex` |
| Printer and paper on a format, and the Check report | `29630b2` | `preflight.ex`, `Pages.survey/2`, Formats page |
| Cover: artwork, preview with guides, cover PDF, template PDF, cover checks | `c9b9f73`, `1e249a2` | `covers.ex`, `typst/cover.ex`, `web/book_cover_live.ex` |

`AGENTS.md` describes each of these in its own conventions; read it first.

## Decisions worth knowing

- **Options are names, not measurements.** A gallery's `"width" => "large"`, a
  format's `"paper" => "cream"`: `Typst.Document` and the previews decide what a
  name comes to. A new option needs no migration.
- **The Pages tab shows the trimmed page; only the generated PDF has bleed.**
  The text stands in the same place either way (word positions were diffed).
- **"For a printer" is off by default**, so existing formats keep links and
  bookmarks. Not yet decided whether new PDF formats should start with it on.
- **A footnote's link cannot be switched off in Typst.** For a printer the real
  mark is hidden at zero width and a plain number is set beside it
  (`flat/1`). A Typst upgrade could disturb this; `document_test.exs` checks it.
- **Transparency is proved absent by exporting to PDF/A-1b in tests**
  (`Typesetter.Nif.pdf/3`). Production files are not PDF/A.
- **Images that may be transparent become JPEG (quality 95) on white** through
  core's `ImageProcessor` (ImageMagick). If that fails the image goes in as it
  was and a warning is logged.
- **An image's printed size is read from the typeset page**: `probes: true`
  wraps each image in a link, and `Pages.survey/2` reads the rectangles, the
  way marks are read. Pixels come from `Galleries.image_sizes/3` (the
  original's size is on the file row, not its instance row).
- **Cover artwork is made outside this tool.** Two images (front, back) with a
  spine set here, or one image from back to front, centred on the spine. The
  cover's page belongs to a format: its width needs the page count, so the book
  is typeset first (`Pages.count/2`).
- **Editors may change the cover**, like a gallery; styles and page templates
  stay owner-only.
- **Work is committed straight onto `main`**; no feature branches.

## Known limits

- **Not yet uploaded to KDP.** Everything is checked against KDP's written
  rules, never against its Print Previewer. This is the biggest open risk.
- `pdfinfo` prints "Suspects object is wrong type (boolean)" on Typst's PDFs.
  Looks harmless (tagged-PDF detail); unconfirmed.
- No trim or bleed box in the PDF: Typst does not write them. KDP does not ask.
- Page-count limits for custom trim sizes are derived from page width; KDP's
  table lists only its standard sizes.
- Small-text findings are estimated from the styles, not measured on the page.
- Blank pages are not counted. (Those inserted before a right-hand opening
  no longer carry a header or page number.)
- Hardcover covers are not made (different wrap, its own numbers).
- The Check runs after Generate for a format that names a printer and the
  page says when it has errors, but nothing is refused and a report still
  lives only in the page's assigns.
- The Cover tab's image picker and colour control were not clicked through in
  a logged-in browser, only rendered and tested through LiveViewTest.
- The host app at `/www/app` still locks `phoenix_live_view` 1.2.15
  (EEF-CVE-2026-144442, XSS in `dynamic_tag/1`); this library's lock is on
  1.2.16 and `mix precommit` passes here.

## Next, in the order suggested

1. **Upload to KDP's Print Previewer.** Needs a book of 24 pages or more; the
   test book has 6. Set the format to KDP, switch on "For a printer", set the
   bleed if a gallery fills its pages, press Check, generate the PDF and the
   cover, upload both as a draft. Fix whatever it flags before building more.
2. ~~Small fixes~~ Done after this was written: no header or footer on
   inserted blank pages, `phoenix_live_view` bumped, the Check runs on Generate.
3. **Reuse the front cover.** Done for the books list (`Covers.front/2`, a
   thumbnail cropped to its right-hand side in one-image mode). The EPUB and
   the web edition do not exist yet; they will need the exact share of the
   one image that is the front, from the format's trim.
4. **Other printers.** A new one is a name in `Formats`, a clause of
   `Preflight.findings/2` and `page_range/1`, paper thickness in `Covers`, and
   a label. Verify IngramSpark's and Lulu's numbers on their own pages first;
   the figures quoted in conversation were from memory.
5. **Hardcover cover.**
6. **Text flowing around a cut-out image.** The author asked for this for
   designed pages. Typst has no built-in wrap, not even around a rectangle.
   Start with a short experiment: can a community package be vendored (the
   typesetter reads no outside files), and does it survive footnotes,
   hyphenation and page breaks? The contour would come from the image's alpha
   channel; flattening for print does not get in the way.
7. **EPUB.** The third file KDP wants; the format's settings exist and nothing
   reads them. The largest remaining piece.

## Working in this repository

- The app at `/www/app` uses this library as a dev path dep and runs under
  supervisor: `supervisorctl restart elixir` loads a change. It runs
  `MIX_ENV=dev`.
- Tests: `MIX_ENV=test mix test` here (about 50 s, 426 tests); then
  `mix quality.ci`.
- After a string change: `mix gettext.extract --merge`, fill `et` and `ru`,
  clear every `#, fuzzy` (also in `en`, where `msgstr` stays empty).
- To look at real output without changing stored data, drive the running node
  over RPC and change the format or the book's settings in memory, then
  rasterise with `pdftoppm`; `qpdf --qdf` shows a PDF's links, bookmarks and
  soft masks.
- A LiveView test for a new book page needs its route in
  `test/support/test_router.ex`.
