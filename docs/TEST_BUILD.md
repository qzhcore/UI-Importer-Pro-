# Test build: 0.4.0-beta.2

Download [UIImporterPro.rbxm](https://github.com/qzhcore/UI-Importer-Pro-/releases/download/v0.4.0-beta.2/UIImporterPro.rbxm)
from the [beta release](https://github.com/qzhcore/UI-Importer-Pro-/releases/tag/v0.4.0-beta.2).
This is a prerelease; GitHub's Latest link may still show an older stable version.

1. In Studio, use **Plugins → Plugins Folder** to open your local plugin folder.
2. Move the previous UI Importer plugin file out of that folder so only one copy
   loads, then copy the downloaded UIImporterPro.rbxm into it.
3. Restart Studio and create a **separate empty test place**.
4. Open UI Importer Pro. Start with **Create new**, **Editable layers**,
   **Preserve aspect**, **Session preview**, and **Document background: Excluded**.
5. Download [responsive-menu.json](../examples/responsive-menu.json) and select it
   through **Import Design File**. It uses native shapes and text, with no uploads.
   On the review screen check the **Place** and destination, then compare **Design size**,
   **Phone**, and **Desktop**. First click **Cancel** and confirm StarterGui is unchanged.
   Choose the file again and click **Import into this place**.
6. Inspect the menu at phone, tablet, 1920×1080, and 3840×2160 sizes. The gray
   document backdrop should be absent. Try Adaptive as a separate new import.
7. Add a LocalScript and a custom attribute to the Title. Change its text/color
   in the JSON without changing its ID or documentId. Select the imported root,
   choose **Update selected import**, and select the modified JSON. Review the matched/new object counts before clicking
   **Update selected import**.
8. Confirm the same Title instance and your script/attribute remain; use Studio
   Undo/Redo once to verify the operation.
9. Test a copy of your PSD/FIG. Review Output and UIImporterWarning attributes.

You can test the core importer now after installing this build. This is **not a
production fidelity sign-off**. Private PSD/FIG visual comparisons previously
showed missing complex effects and font differences. Background removal is
conservative, not image segmentation. Arbitrary desktop layouts do not
automatically become usable portrait designs.

Session preview artwork does not survive restarting Studio. Persistent upload
mode sends assets to Roblox and requires owner access/moderation. End-to-end
persistent upload and Creator Store distribution remain release checks.
The new review screen has automated workflow coverage, but its interactive widget
acceptance check is still pending: this unpublished test session cannot grant the
Studio plugin-authoring MCP permission. Also check closing the panel during review,
Cancel during an upload, and cleanup on plugin unload.

See [artwork storage](ARTWORK_STORAGE.md) and [architecture](ARCHITECTURE.md).
