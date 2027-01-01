# Video scopes for the Mac app

> Where the scopes sit was changed by `2027-01-01-mac-palette-layout-design.md`.

Approved 2027-01-01.

**Intent.** Judge tone and colour with the instruments of DaVinci Resolve without leaving the photo, two at a
time, arranged like Lightroom Classic 16 (histogram and vectorscope at the top of the right panel).

**What the user gets**
- Up to two scopes stacked above the controls. Each can be any of: histogram, waveform, parade, vectorscope,
  CIE chromaticity. The same scope may be used twice with different settings.
- The height of each can be dragged; either can be closed. H shows or hides them together.
- Kind, options and heights are remembered.
- Histogram: RGB / YRGB, reference levels.
- Waveform: Y / RGB / CbCr with R, G, B switches. Parade: RGB / YRGB / YCbCr.
  Both: colorize, extents, low pass filter, scale (10 bit, 12 bit, %, mV), reference levels.
- Vectorscope: 2x saturation zoom, skin tone line, all / shadows / midtones / highlights, colorize, extents.
- CIE: 1931 xy / 1976 u'v', one or two gamut triangles, colorize.
- The colour under the pointer is marked on every scope.

**Not included.** HDR (nit) scales, video levels, the iPhone app.

**Approaches.** (1) In the right panel, as Lightroom does: chosen, costs no photo area. (2) A floating window as in
Resolve: covers the photo or needs a second screen. (3) A strip under the photo: makes the photo smaller.

**Builder's calls**
- Measures the rendered preview in its own colour space (sRGB or Display P3), sampled to 1280 px. Luma and
  chroma use that space's own luma weights, so neutral is always centred.
- The scopes measure the edit; while the original is shown only the pointer marker is hidden.
- Two scopes never take more than 60 % of the panel; they shrink together on a small window.
- All measuring is pure Swift in `SOLBELibrary` and tested there; the app only draws.
