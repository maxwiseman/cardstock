# Shared drafts

In Safari, Notes, Photos, or another app, select a short passage, a webpage link or one image and choose **Share → Cardstock**. You can edit either side immediately or leave one blank. **Save Draft** puts the result in **Shared Drafts** on that device.

Open **Shared Drafts** in Cardstock, choose a draft, select a deck and finish the question and answer. An image can go on either side. **Add Card** saves the card and removes the draft. If you change your mind, **Discard Draft** removes the local copy after confirmation.

<p>
  <img src="Share.jpg" width="245" alt="Safari sharing Example Domain to the editable Cardstock draft screen">
  <img src="ReviewDraft.jpg" width="245" alt="Choosing a deck and category in Cardstock before adding the card">
</p>

## Privacy and limits

- The extension keeps drafts in the private App Group container shared with Cardstock. It never opens the SQLite library or uploads a draft. A saved card follows the library’s usual sync settings.
- A shared HTTP or HTTPS URL becomes the editable source. Cardstock can use text or a title supplied by the host app. It never fetches the page.
- The combined question and answer must fit in 64,000 UTF-8 bytes, and the source can contain up to 1,000 characters.
- Share one image of up to 20 MB and 64 megapixels. Cardstock re-encodes a single orientation-corrected frame up to 1,600 pixels on the long edge and 8 MB, leaving out original metadata. For a scan, crop to the diagram or paragraph first.

## Extension setup

The macOS and iOS extension uses the same `ShareExtension/Info.plist` and Swift files. Include `Shared/GroupContainer.swift` and `Shared/SharedDraft.swift` in both the app and share extension. The app and extension must be signed for the same App Group and include its identifier in the `CardstockAppGroup` Info.plist entry. The extension reads it from `CARDSTOCK_APP_GROUP`. With sharing unavailable, Cardstock leaves the ordinary library and card editor usable.

To check a signed build, save a link, a selected sentence and a picture as separate drafts. Confirm that Cancel in the extension leaves no draft. Quit and reopen Cardstock, then inspect the three drafts. Discard one, add the others to a test deck, and confirm that the source and picture are preserved. Check that other devices receive only the saved cards.
