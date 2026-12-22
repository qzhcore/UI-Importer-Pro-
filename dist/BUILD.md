# UI Importer Pro 0.4.0-beta.2

Built from the accompanying source using Rojo 7.6.1 on 2026-12-21.

- Artifact: UIImporterPro.rbxm (91,370 bytes)
- SHA-256: 0979393C4A9DB8D092529B7061B37407321A3F33A179995DCFCD350FEB1D4E5F
- Plugin entry point uses RunContext.Plugin; all 38 bundled scripts compile.
- 89 automated regression cases pass, including 14 review workflow cases.
- Five native Studio smoke cases pass for three root types, flow/absolute layout,
  and temporary image pixel readback. No remote uploads were performed.
- Native architecture checks preserve scripts, custom data, instance identity and
  a live event connection. Padded geometry matches at 400/800 widths.
- Source/test lint and formatting checks pass.

The review screen displays a generated preview and destination before import.
Persistent image uploads start only after approval; cancelling discards staging.
The new widget's interactive/capture check is pending: the unpublished test place
cannot grant Studio's plugin-authoring MCP permission. Native checks above cover
conversion/layout, not the new screen's interaction or visual fidelity.

Install and test in a separate empty place using [these steps](../docs/TEST_BUILD.md).
This package contains plugin code only, with no private designs or test place.
Complex PSD/FIG fidelity, real persistent-upload acceptance and Creator Store
support remain unfinished; see [validation](../docs/REFACTOR_VALIDATION.md).
