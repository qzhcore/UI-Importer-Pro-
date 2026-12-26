# UI Importer Pro

[![Version](https://img.shields.io/badge/version-0.5.0--beta.1-1687ff)](wally.toml)
[![CI](https://github.com/qzhcore/UI-Importer-Pro-/actions/workflows/ci.yml/badge.svg)](https://github.com/qzhcore/UI-Importer-Pro-/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-f1c40f)](LICENSE)

UI Importer Pro turns layered Photoshop PSD and native Figma `.fig` files into
organized, responsive, script-ready Roblox UI under `StarterGui`.

This is beta software. Keep a copy of the source design and test the generated
UI before shipping it in a live experience.

## Download and install

1. Download `UIImporterPro.rbxm` from the
   [latest GitHub release](https://github.com/qzhcore/UI-Importer-Pro-/releases/latest).
2. In Roblox Studio, open **Plugins → Plugins Folder**.
3. Move `UIImporterPro.rbxm` into the folder that opens.
4. Restart Studio.
5. Open the **Plugins** tab and click **UI Importer Pro**.

If the toolbar button is missing, see
[Troubleshooting](docs/TROUBLESHOOTING.md#the-toolbar-button-is-missing).

## Import a design

1. Open the plugin and click **Choose Design File…**. Pick a `.psd` or `.fig`.
2. For Figma files, tick the screens you want. Each becomes its own root.
3. Choose the options:
   - **Create as**: `ScreenGui`, `SurfaceGui`, or `BillboardGui`.
   - **Screen sizing**: *Keep proportions* (default) or *Stretch to fill*.
   - **Layers**: *Keep every layer*, or *Merge pictures* for lighter UI.
   - **Text**: *Editable when possible*, or *Always exact pictures*.
   - **Images**: *Preview* (temporary) or *Upload to my account* (permanent).
4. Click **Import**. The button turns into **Cancel** while it works.
5. Test with Studio's Device Emulator before shipping.

> **Preview images are temporary.** Studio can drop them when the place is
> reopened or published. Use **Upload to my account** for work you keep.

The complete walkthrough is in the [User Guide](docs/GUIDE.md).

## What gets generated

Every imported screen becomes a uniquely named root under `StarterGui` with:

- a `Canvas` whose contents use Scale, so the UI looks the same at any size;
- one separate object per design layer, in the original groups;
- native frames, corners, strokes, gradients, and text where Roblox can match
  the design exactly;
- a picture of the layer, with its effects drawn in, everywhere else;
- `UIImporter…` attributes and the `UIImporterGenerated` tag; and
- one Undo step per screen.

Text drawn as a picture keeps its wording in the `UIImporterText` attribute.

## Layer naming hints

Use a class hint at the beginning of a PSD or Figma layer name when automatic
inference is not enough:

| Design layer name | Roblox class |
| --- | --- |
| `[ImageButton] Play` or `[Button] Play` | `ImageButton` |
| `[TextButton] Buy` | `TextButton` |
| `[TextLabel] Coins` or `[Text] Coins` | `TextLabel` |
| `[Input] Search` | `TextBox` |
| `[Scroll] Inventory` | `ScrollingFrame` |
| `[ViewportFrame] Character Preview` | `ViewportFrame` |
| `[VideoFrame] Trailer` | `VideoFrame` |
| `[UIListLayout] Items` | `UIListLayout` |
| `[UIGridLayout] Shop` | `UIGridLayout` |
| `[UICorner] Rounded` | `UICorner` |
| `[UIStroke] Border` | `UIStroke` |
| `[UIGradient] Fade` | `UIGradient` |
| `[UIPadding] Insets` | `UIPadding` |

See [Scripting Imported UI](docs/SCRIPTING.md) for safe runtime patterns.

## Compatibility

### PSD

- RGB and grayscale, 8 or 16 bits per channel; raw, RLE, and ZIP layer data.
- Groups, visibility, opacity, fill opacity, clipping, and all blend modes.
- Layer masks and vector masks.
- Strokes, drop and inner shadows, outer and inner glows, color and gradient
  overlays. Bevel is approximate.
- Not supported: PSB, CMYK, 32-bit channels, adjustment layers, satin, and
  pattern overlays. These are reported in Output.

### Figma `.fig`

- Frames, groups, components, instances and their overrides, vectors, and text,
  drawn from the outlines stored in the file.
- Solid, linear, radial, angular, diamond, and image fills (PNG and JPEG).
- Strokes, masks, blend modes, opacity, shadows, and layer blur.
- Not supported: custom shader fills, glass, noise and texture effects, emoji in
  text, and WebP or GIF fills. These are reported in Output.

### Good to know

- Blend modes are drawn into the layer against what is behind it. It looks right
  where it was designed; moving it elsewhere keeps the old blend.
- Auto-layout is imported at its designed positions. Use the `[UIListLayout]`
  naming hint where you want a live Roblox layout.
- Large, detailed screens can use a lot of texture memory. Output warns about
  them; **Merge pictures** reduces it.

## Responsive behavior

**Keep proportions** adds a `UIAspectRatioConstraint`, so nothing is distorted.
Screens with another shape show empty space at the edges.

**Stretch to fill** fills the whole device-safe area and distorts the design on
other screen shapes.

Neither mode can invent a new portrait layout from a flat desktop PSD. Test
phone, tablet, desktop, console, and any supported VR targets in Studio and make
intentional layout changes where necessary.

## Development

```bash
git clone https://github.com/qzhcore/UI-Importer-Pro-.git
cd UI-Importer-Pro-
aftman install
rojo build default.project.json --output UIImporterPro.rbxm
```

Before opening a pull request:

```bash
stylua --check src
selene src
rojo build default.project.json --output UIImporterPro.rbxm
```

Read [Contributing](CONTRIBUTING.md), [Security](SECURITY.md), and the
[Changelog](CHANGELOG.md) before contributing or reporting a problem.

## Documentation

- [User Guide](docs/GUIDE.md)
- [Scripting Imported UI](docs/SCRIPTING.md)
- [Troubleshooting and Limitations](docs/TROUBLESHOOTING.md)
- [Discord Server Blueprint](docs/DISCORD_SETUP.md)
- [Beta Launch Checklist](docs/LAUNCH_CHECKLIST.md)
- [Privacy](PRIVACY.md)
- [Hosted website](https://qzhcore.github.io/UI-Importer-Pro-/)

## License

UI Importer Pro is available under the [MIT License](LICENSE).
