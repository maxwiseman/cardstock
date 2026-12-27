# Using Cardstock with Apple devices

## Shortcuts

In Shortcuts, search for Cardstock and choose an action.

- **Review Cards** opens a review session with due cards first, followed by new cards. If you are caught up, it opens Due Today.
- **Practice Deck** lets you choose a deck by name and starts a practice session. Practice leaves its schedule unchanged.

Both actions run in the foreground. You can add either one to a shortcut or ask Siri to “Review cards in Cardstock” or “Practice a deck in Cardstock.” If you are editing or studying, Cardstock waits until you finish or dismiss that sheet before it opens the latest request.

## Spotlight

Turn on **Show Cards in Spotlight** in Settings on each device where you want to search for cards. This is off by default. The local search index contains deck names, the first 1,024 characters of card fronts, categories and up to 20 tags per card. It omits answers, attachments, notes and scores. Selecting a result opens that card.

The app checks for changes while running and rebuilds the index at launch. Edits made by agents while Cardstock is closed appear after you reopen it. Turning off the setting removes Cardstock’s indexed cards on that device. A stale result cannot open a deleted card.

To try it with the examples, search for “kerning” on your iPhone and choose **What is kerning?** under Cardstock. This opens the [Typography card](EditCard.jpg) in Principles of Design. Close the editor to see the rest of that deck.

## Handoff

Enable [Handoff](https://support.apple.com/en-us/102426) on both devices and leave **Continue with Handoff** on in Cardstock. Open a deck on one device, then use the Cardstock Handoff icon in the Dock on Mac or the Handoff option in the iPhone app switcher.

Handoff transfers the deck ID and, if a study card is showing, its card ID. The receiving device must already have the same deck and card, typically through iCloud sync. A visible card opens as a one-card practice session with the answer hidden. Your typed response, current grade, timer and remaining queue stay on the first device. No grade is submitted by Handoff.

## Integration checks

- Use a regular library with test data. The isolated demo and libraries selected through the environment are excluded from Spotlight and Handoff.
- Confirm that both actions are available under Cardstock in Shortcuts. Run a saved Practice Deck shortcut after renaming a deck, then test with an editor open.
- With Spotlight enabled, search for a distinctive prompt. Change that prompt, reopen the result and delete the card. Verify that the old result disappears. Disable the setting and check that other apps' results remain.
- On two signed devices, confirm that handing off a deck opens the corresponding deck and handing off a revealed answer opens its question without changing the scheduled due date.

The app declares its custom activity type in the app target’s NSUserActivityTypes array. See Apple’s [App Shortcuts](https://developer.apple.com/documentation/appintents/app-shortcuts), [Core Spotlight](https://developer.apple.com/documentation/corespotlight) and [Handoff](https://developer.apple.com/documentation/foundation/implementing-handoff-in-your-app) documentation.
