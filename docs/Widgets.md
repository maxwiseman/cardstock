# Daily Review

Add **Cardstock → Daily Review** from the widget gallery on Mac, iPhone or iPad. On the iPhone Lock Screen, choose the inline count, circular count or rectangular summary. Tap the widget to open Review.

- The headline counts scheduled cards that are due. New cards have no due date and stay out of this count.
- The seven bars show graded reviews by day. Recall is the share graded Hard, Good or Easy. Quizzes, written answers and practice sessions stay out of these figures.
- If the widget says **Open Cardstock**, launch the app to publish the latest totals. Run it on each device you use.

<img src="Widget.jpg" width="245" alt="Daily Review in the iPhone gallery with the seven-day summary and review shortcut">

## How updates work

Cardstock prepares a small local file containing counts and dates. The widget receives no prompts, answers, personal notes, deck names or identifiers. It has no database or CloudKit connection. The host publishes again after a study session, an edit, or a sync that changes these counts.

The timeline rolls over at local midnight. While the app is closed, scheduled counts advance in quarter-hour groups for the next seven calendar days. After that, the widget asks you to open Cardstock for fresh counts. The system may defer updates. [Apple’s widget refresh guidance](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)

## Building and verifying

Build the widget extension with `Widgets/Info.plist`. Include `Shared/GroupContainer.swift` and `Shared/WidgetSnapshot.swift` in both targets. Set `CardstockAppGroup` in both property lists to the same registered group identifier, using `$(CARDSTOCK_APP_GROUP)`. The app and widget must have that App Groups entitlement. Without a shared container the app skips publishing, and the widget can still launch `cardstock://review`.

Run `swift test --package-path Kit --filter WidgetMetricsTests` for schedule boundaries, deletion, unseen cards and review counts across a daylight-saving transition. For device testing, compare the widget with the seven-day Reviews report, complete a session and return to the Home Screen. Confirm the widget count changes and the Lock Screen action opens Cardstock without displaying a question or answer on the Lock Screen.
