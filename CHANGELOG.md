# Changelog

All notable changes to UI Importer Pro are documented here.

## [Unreleased]

## [0.5.0-beta.1] - 2026-12-25

### Added

- Screen picker: choose which Figma screens to import; each gets its own root.
- Figma designs are drawn from the vector outlines in the file: every gradient
  type, image fills, strokes, text, masks, blend modes, shadows, and blurs.
- Photoshop blend modes, layer and vector masks, clipping, fill opacity, group
  opacity, layer effects, 16-bit channels, grayscale, and ZIP layer data.
- JPEG fills, component instance overrides, and shared Figma styles.
- Permanent image upload, layer merging, progress, and Cancel.
- End-to-end tests that import generated PSD and FIG files and compare the
  resulting Roblox UI with the design.

### Changed

- Layers stay separate objects. The flattened `RenderedDesign` picture and the
  invisible overlays are gone.
- All geometry and strokes use Scale, so imports match at every resolution.
- *Keep proportions* is the default sizing mode.
- Figma auto-layout is imported at its designed positions.
- Artwork is packed into shared textures; repeated pictures are stored once.

### Fixed

- Figma imports no longer use the file's small thumbnail as artwork.
- Figma screens on one page are no longer squeezed into a single UI.
- Fonts Roblox lacks are no longer replaced with a different font.
- Large files no longer freeze Studio while decoding.

## [0.3.0-beta.3] - 2026-07-29

### Added

- Standard PSD import for RGB, 8-bit raw and RLE layer pixels.
- Native Figma `.fig` decoding for Kiwi scene graphs.
- `ScreenGui`, `SurfaceGui`, and `BillboardGui` root selection.
- Adaptive and preserve-aspect sizing modes.
- Embedded DataModel-scoped artwork with tiling for large images.
- Layer-name hints for Roblox UI classes, layouts, constraints, and modifiers.
- Source metadata attributes and the `UIImporterGenerated` tag.
- Device-safe ScreenGui behavior and touch-target constraints.

### Fixed

- Plugin package now contains the required `Logic` modules.
- Toolbar name, icon, hover description, and dock-widget opening behavior.
- Photoshop bottom-to-top layer order.
- Photoshop group reconstruction.
- RLE-compressed PSD composite decoding.
- Empty unsupported raster layers no longer cover valid UI.

### Changed

- PSDs with Photoshop effects use the exact rendered composite for visual
  fidelity with aligned, transparent Roblox semantic controls for scripting.
- Imports are always created under `StarterGui` as one undoable operation.

### Known limitations

- PSB, CMYK, 16/32-bit PSDs, and ZIP-compressed individual layer pixels are not
  supported.
- JPEG/WebP image fills, non-linear gradients, inner shadows, blur, masks, and
  complex vector geometry use the embedded Figma preview when one is present;
  their semantic layers remain native approximations.
- A flat desktop composition cannot automatically become a purpose-designed
  portrait layout.

[0.5.0-beta.1]: https://github.com/qzhcore/UI-Importer-Pro-/releases/tag/v0.5.0-beta.1
[0.3.0-beta.3]: https://github.com/qzhcore/UI-Importer-Pro-/releases/tag/v0.3.0-beta.3
