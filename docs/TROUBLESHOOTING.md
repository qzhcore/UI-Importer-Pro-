# Troubleshooting and Limitations

## The toolbar button is missing

1. Confirm the file is named `UIImporterPro.rbxm` and is inside the folder
   opened by **Plugins → Plugins Folder**.
2. Remove older duplicate copies such as `UIImporterPro (1).rbxm`.
3. Restart Roblox Studio.
4. Check the Output window for the first plugin error.

The toolbar button should say **UI Importer Pro** and use the configured plugin
icon.

## `Logic is not a valid member of Plugin`

This means the `.rbxm` was built with an incomplete hierarchy. Install the
release build, which contains the `Logic` modules inside the plugin model. Do
not copy only `init.server.luau` into the Plugins folder.

## Clicking the toolbar button does nothing

- Open **View → Output** and check for the first error.
- Make sure only one current copy of UI Importer Pro is installed.
- Restart Studio after replacing the file.
- Re-download the release if the local file is unusually small or corrupted.

## The PSD is rejected

Verify that it is:

- a standard `.psd`, not a `.psb`;
- RGB color mode;
- 8 or 16 bits per channel; and
- no larger than Studio's 100 MB local-file limit.

CMYK, 32-bit documents, and PSB are not supported in this beta.

## The import is blank or gray

- Confirm the import completed with a green status message.
- Expand the generated root and `Canvas` in Explorer.
- If several screens were imported, only the first `ScreenGui` is `Enabled`.
- Make sure no old full-screen Frame from another GUI is covering the import.
- Test the generated `ScreenGui` in Play mode under `PlayerGui`.

## The pictures disappeared after reopening the place

They were imported with **Preview (temporary)** storage. Import again with
**Upload to my account** to store them as Roblox image assets.

## Something looks different from the design

Check **View → Output**. The importer lists everything it could not reproduce,
such as adjustment layers, custom Figma shaders, or unsupported image formats.
If text looks slightly different, import with **Always exact pictures**.

A layer with a blend mode looks right only where it was designed, because the
blend with its background is drawn into the picture.

## The design stretches

Re-import with **Keep proportions**. Empty space on screens with another shape is
expected and prevents distortion.

## Studio or the game is slow with an imported screen

Very detailed screens can contain thousands of pictures. Import with
**Merge pictures**, and import only the screens you need.

## The design is too small on a phone

A wide desktop composition cannot automatically become a good portrait design.
Create a mobile composition, split the UI into responsive groups, or adjust the
generated constraints after import. Test with Studio's Device Emulator.

## A SurfaceGui or BillboardGui is invisible

Set the generated root's `Adornee`.

- `SurfaceGui`: assign a BasePart and choose the correct `Face`.
- `BillboardGui`: assign a BasePart or Attachment and adjust `StudsOffset`.

The root includes a `UIImporterSetupRequired` attribute describing this step.

## A ViewportFrame or VideoFrame is empty

These classes need Roblox content after import:

- `ViewportFrame`: add a `Camera` and 3D instances.
- `VideoFrame`: assign an uploaded Roblox video asset.

## A picture looks soft

Pictures are drawn at the size of the design, so a small design looks soft on a
large screen. Design at 1920×1080 or larger for full-screen UI.

## Re-import created a duplicate

That is intentional. Imports do not overwrite or merge with existing UI.
Compare the new root, reconnect scripts, and then delete the old root. Use Undo
immediately after import to remove the new hierarchy as one operation.

## Reporting a bug

Open a
[bug report](https://github.com/qzhcore/UI-Importer-Pro-/issues/new?template=bug_report.yml)
and include:

- UI Importer Pro version;
- Roblox Studio version and operating system;
- PSD or `.fig` document properties;
- selected root class and sizing mode;
- exact Output errors; and
- a minimal file that reproduces the problem, if it is safe to share.

Do not publicly attach confidential client artwork. Replace it with a minimal
test file or contact the maintainers privately.
