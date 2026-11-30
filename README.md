# Heard You Say

Heard You Say turns a contractor's spoken walkthrough of a job into estimate line items in the **homeowner's** app (iOS), asks the questions that are still open while the contractor is in the room, and in the evening compares two contractors line by line.

There are many "voice to estimate" apps for contractors. This one sits on the other side of the table: the person who has to compare the bids. Home improvement contractors are a top-3 consumer complaint category at 41 US state and local agencies (Consumer Federation of America, 2024 data).

**Demo video (2:32):** https://youtu.be/mhm0qv07MS0

## No Mac? See a full run

You do not need a Mac to judge Heard You Say. The demo video (https://youtu.be/mhm0qv07MS0, 2:32) is recorded in the iOS Simulator and shows the whole path: the walkthrough, the Ask-now cards, the evening comparison of two bids and the confirmation email. The steps in [Judge it in 90 seconds](#judge-it-in-90-seconds) follow it in order, and the screenshots there are from the run recorded for the video. It is a recording, not a hosted app.

## Judge it in 90 seconds

What the video shows, in order (recorded in the iOS Simulator on a Mac; the walkthrough audio is a recording with synthetic voices, played muted, and the text on screen is what Apple's `SpeechTranscriber` recognized from it live):

1. **Walkthrough.** Contractor A walks through a guest bath. Each finished sentence becomes an estimate line shortly after it is said. A phone badge means the line was read on the device; a filled cloud badge means it is Gemini's reading (an outlined cloud: the cloud check is running or agreed).
2. **Lines with prices.** The model copies the item and the price words; code computes the number. "Shower valve is 400. No, make it 450." ends as one line at $450, not two.
3. **Ask-now cards.** A rate outside its plausible range never becomes a line: "Floor tile labor is 850 a foot" turns into "Ask now: floor tile labor — did you mean $8.50 a foot?", while the contractor is still in the room. With "Check prices in the cloud" off, the walkthrough sends no AI requests (live run: 0 cloud calls on 15 sentences); with it on, a doubtful on-device answer is replaced by Gemini's reading and badged.
4. **Evening comparison.** Two bids line by line. Gemini, through Firebase AI Logic in the cloud, only pairs the items by name and unit; every amount in the table is filled in by code from the confirmed lines. "Not priced yet" and "not mentioned" become questions for tomorrow; "excluded" is marked.
5. **Confirmation email.** Assembled by code from a template and the contractor's confirmed lines, not written by Gemini, with the open questions at the end.

**To run it yourself** (Mac with Apple silicon, Xcode 27.2, iOS 27 simulator): follow [Run it in the iOS Simulator (for judges)](#run-it-in-the-ios-simulator-for-judges) — 1) your own Firebase project with Firebase AI Logic, Anonymous Auth, Firestore and an App Check debug token; 2) build with `HYS_FIREBASE_PLIST`; 3) start the Mac speech bridge and tap **Start listening**. This repository ships no Firebase config or key: without your own Firebase project the cloud price check and the evening comparison do not answer, and the walkthrough calls Apple Foundation Models directly instead of through Firebase AI Logic.

| Walkthrough with Ask-now cards | Evening comparison of two bids | Confirmation email |
|---|---|---|
| <img src="docs/media/walkthrough-ask-now.png" width="260" alt="Walkthrough screen: the contractor's sentences, estimate lines with a phone badge, and two yellow Ask-now cards, one asking whether floor tile labor at 850 a foot meant $8.50 a foot"> | <img src="docs/media/evening-comparison.png" width="260" alt="Compare bids screen: totals for Contractor A and Contractor B and a line-by-line table with amounts, not priced yet, not mentioned and excluded markers"> | <img src="docs/media/confirmation-email.png" width="260" alt="Confirmation email draft listing the confirmed lines with amounts, the total, and the questions still open"> |
| Sentences on the left, lines on the right; a price that does not fit becomes a question, not a line. | Gemini pairs the items; every dollar comes from the confirmed lines. | Built by code from a template; the model writes none of it. |

Screenshots are from the iOS Simulator run recorded for the video. "halloway" in the first line of the email is a speech recognition error for "haul-away" (see [Platform findings](#platform-findings)); we left it as recognized.

> Status: the iOS app (`ios/HeardYouSayApp`: walkthrough, the "Check prices in the cloud" switch, confirm list, evening comparison of two bids, confirmation email), the core libraries and the Mac speech bridge for the demo.
>
> The demo video was recorded in the iOS Simulator on a Mac; speech recognition and Apple Foundation Models run locally on the Mac, no cloud. Only the cloud price check (on by default; the homeowner can turn it off) and the evening comparison call Gemini through Firebase AI Logic.

## How it works

| Step | Where | What runs |
|---|---|---|
| Contractor speaks during the walkthrough | On the device | Apple's on-device speech recognition (Speech framework). **This is not Firebase AI Logic** — it is the system API; we only use its text. |
| Each finished sentence → estimate line | On the device | Apple Foundation Models through Firebase AI Logic with our own tools `add_line_item`, `tick_checklist`, `flag_unclear` (`parse_mode = tools_span`, the variant the core measurement chose). The model copies the item and the price **words**; code turns "forty-two hundred" into 4200, checks the unit, the plausibility and the sum. |
| Something is missing or odd | On the device | An **Ask now** card: "Tile: is material included?", "Baseboards: did you mean $8.50 a foot?" (a speech error turned "eight-fifty a foot" into "850 a foot"). A rate outside its range is never shown as a line: cheap work has tighter ranges by keyword (paint, trim, underlayment, house wrap…), so "a hundred and fifty a square foot" for paint becomes "did you mean $1.50?". |
| Questionable sentence | On the device | Code finds the reasons to doubt an answer — the on-device model failed, a heard price no line took, price words not in the sentence, low confidence, an unclear item, an implausible rate — and marks the sentence with a **?**; a heard price nobody took becomes "$8,500: what is it for?". |
| "Check prices in the cloud" (**on** by default, the homeowner can switch it off) | Cloud, only while the switch is on | Every sentence with a number, and every questionable one, is read again by Gemini through Firebase AI Logic (one request, JSON schema). A weak device answer is replaced by a better cloud answer; a confident one is compared, and a disagreement becomes an Ask-now card ("Vanity: $4,200 or $450?"). The on-device answer is shown first; the check gives up after `cloud_timeout_ms`. While the switch is off, the on-device-only model is used and no cloud model is called for a sentence. |
| Contractor confirms the list | On the device | No model. Only confirmed lines, plus the names of items still open, go into the evening comparison. |
| Evening: compare two bids, draft a confirmation email | Cloud (`ONLY_IN_CLOUD`) | Gemini matches line ids of bid A and bid B (item names and units only); every amount in the table is filled in by code from the bids. On iOS the confirmation email is assembled by code from a template (`ConfirmationDraft.make` in `ios/HeardYouSayCore/Sources/HYSCore/CompareQuestions.swift`), not written by Gemini; the `web/core` port can ask Gemini for the wording with placeholders (`{{L1}}`, `{{TOTAL}}`) that code fills with the bid's own figures. Only the pairing of line ids is cached in Firestore; the table is rebuilt from the bids on every read. |

The demo runs in the iOS Simulator on a Mac (deployment target iOS 26.0, tested in the iOS 27 simulator; the on-device model needs Apple Intelligence). In the simulator, speech is recognized on the Mac by `mac/hys-bridge` and streamed to the app.

### Data flow

- With "Check prices in the cloud" on (the default), the text of each sentence that contains a number is read again by Gemini through Firebase AI Logic. With it off, the walkthrough sends no AI requests (test: 0 cloud calls on 7 sentences; live run: 0 cloud calls on 15 sentences, while the same log shows 12 cloud calls with the switch on). The evening comparison still makes one Gemini call, with item names and units only.
- Audio: with the microphone input (a real device; not used for this demo) the app hands microphone buffers to Apple's on-device `SpeechAnalyzer` and to nothing else in this code; the parser works on the recognized text. In the simulator the recognized text comes from the Mac speech bridge (`mac/hys-bridge`).
- `CloudLine` is the only shape a line has in the evening comparison: item, scope, unit, price, quantity, totals — no sentence text, no sentence id. Tests on both sides (Swift and TypeScript) fail if anything else rides along, and the Firestore rules refuse unknown fields.

## How AI was used

Three model calls, all through Firebase AI Logic:

| Call | Model | Code |
|---|---|---|
| Each finished sentence, cloud check off | Apple Foundation Models on the device, `.systemModel()` | `ios/HYSFirebase/Sources/HYSFirebase/HYSFirebase.swift:41`, with our tools from `ios/HeardYouSayCore/Sources/HYSTools/Tools.swift` |
| Each finished sentence, cloud check on | `HybridModel(primary: .systemModel(), secondary: .geminiModel(name:))`: Apple first, Gemini only if the on-device model is unavailable; then sentences with a number, and questionable ones, are read again by Gemini (`cloud_model`) | `HYSFirebase.swift:40`, `:42`, `:126`; router `ios/HeardYouSayCore/Sources/HYSTools/SentenceParser.swift` |
| Evening comparison of two bids | Gemini in the cloud (`compare_model`), item names and units only | Swift `HYSFirebase.swift:146-152`; Web `web/core/src/firebase.ts:55-56` (`InferenceMode.ONLY_IN_CLOUD`), `web/core/src/compare.ts` |

The models read words; code does the numbers. A model copies the item and the price words ("forty-two hundred"); code turns them into 4200, checks the unit and the plausible range, and adds up the totals. In the comparison, every dollar in the table and in the email comes from the confirmed lines, not from the model.

## Run it in the iOS Simulator (for judges)

There is no TestFlight build. The app runs in the iOS Simulator on a Mac, the way the demo was recorded.

**You need:** a Mac with Apple silicon, macOS 27 with Apple Intelligence turned on (the simulator uses the Mac's on-device model), Xcode 27.2 with an iOS 27 simulator runtime (we tested iOS 27.1 and 27.2; an iOS 26.x simulator on a macOS 27 host could not load the model), and, optionally, XcodeGen 2.48 (`brew install xcodegen`) — `HeardYouSay.xcodeproj` is already in the repository, so `xcodegen generate` is only needed if you change `project.yml`.

1. **Firebase project (needed for the cloud check and the evening comparison; the walkthrough works without it).** In your own Firebase project (Spark plan is enough):
   - add an iOS app with bundle ID `com.retailbox.heardyousay` and download its `GoogleService-Info.plist`; keep it outside the repository;
   - for the Web live checks in `web/core` only: add a Web app and save its config JSON as `firebase/web-config.json` (ignored by git) or point `HYS_WEB_CONFIG_FILE` to it;
   - turn on Firebase AI Logic with the Gemini Developer API, Anonymous Authentication and Cloud Firestore; deploy the rules with `firebase deploy --only firestore:rules` (uses `firebase.json` and `firestore.rules`); Remote Config is optional, the code has the same defaults as `remoteconfig.template.json`;
   - App Check: Debug builds install the App Check debug provider. On the first launch the Xcode or simulator console prints `Firebase App Check debug token: …`; add that token in the Firebase console (App Check → Apps → Manage debug tokens) or with `firebase appcheck:debugtokens:create`. You can also pass your own token at launch with `SIMCTL_CHILD_FIRAAppCheckDebugToken=<token> xcrun simctl launch …`.
2. **Build the app:**
   ```bash
   cd ios/HeardYouSayApp && xcodegen generate
   xcodebuild -project HeardYouSay.xcodeproj -scheme HeardYouSay -destination 'generic/platform=iOS Simulator' \
     -derivedDataPath build/dd build HYS_FIREBASE_PLIST=/path/outside/the/repo/GoogleService-Info.plist
   xcrun simctl boot '<iOS 27 simulator>'
   xcrun simctl install booted build/dd/Build/Products/Debug-iphonesimulator/HeardYouSay.app
   ```
   Without `HYS_FIREBASE_PLIST` (no Firebase project of your own) the app calls Apple Foundation Models directly through Apple's FoundationModels framework (`ios/HeardYouSayCore/Sources/HYSTools/SentenceParser.swift:35`), **not** through Firebase AI Logic, and the cloud check and the evening comparison are unavailable ("Comparing needs the cloud, and Firebase is not set up in this build."). The Firebase AI Logic path (`.systemModel()` and `HybridModel`) runs only with your own Firebase project from step 1.
3. **Give it speech.** The simulator has no working on-device speech recognition, so `mac/hys-bridge` recognizes speech on the Mac with Apple's `SpeechTranscriber` and streams the text to the app over `ws://127.0.0.1:47800`. Any spoken recording works, for example one made with `say`:
   ```bash
   cd mac/hys-bridge && swift build -c release
   say -o /tmp/walkthrough.aiff "Tile in the shower, forty-two hundred. Vanity with the top, four-fifty. Paint is on you."
   .build/release/hys-bridge /tmp/walkthrough.aiff --wait-client
   ```
   Then open Heard You Say in the simulator and tap **Start listening**. The recording plays muted; lines appear as each sentence is recognized. When it ends, tap **Show Contractor A to confirm** and tap each line to confirm it (only confirmed lines are compared). For the evening comparison: start the bridge again with a second recording, open Settings (gear icon) → **Start Contractor B's walkthrough**, tap **Start listening** again, and when it ends tap **Show Contractor B to confirm** and confirm the lines; then Settings → **Compare with Contractor B**. Without confirmed lines from both contractors the app says "Confirm the lines with both contractors first".

**Without the on-device model** (Apple Intelligence off, or an iOS 26 simulator): the app does not crash, but sentences with a price become Ask-now questions (for example "Ask now: $4,200 — what is it for?") instead of lines.

**What you can see without an iPhone:** everything in the demo — the walkthrough, Ask-now cards, the "Check prices in the cloud" switch, the confirm list, the comparison and the email draft. The only part that needs an iPhone is the microphone path (`InputMode.mic`: microphone buffers into `SpeechAnalyzer` on the phone); in the simulator the same recognizer runs on the Mac instead.

## Repository

| Path | What |
|---|---|
| `ios/HeardYouSayCore` | Swift package, no Firebase dependency. `HYSCore`: estimate model, spoken-number normalizer, plausibility checks, sums in cents, checklist, Remote Config defaults. `HYSTools`: the Foundation Models tools, guided-generation spans, sentence router. |
| `ios/HeardYouSayApp` | The iOS app (SwiftUI, iOS 26): the walkthrough screen (the contractor's sentences, the lines they became, Ask-now cards, a "?" on questionable lines, who answered each line), the "Check prices in the cloud" switch, the confirm list, and two live inputs: the device microphone through `SpeechAnalyzer` + `SpeechTranscriber`, and the Mac speech bridge for the simulator. XcodeGen spec `project.yml`; the Firebase config is copied in at build time from outside the repo (`HYS_FIREBASE_PLIST`). |
| `mac/hys-bridge` | Mac helper for the demo: plays a walkthrough recording muted, recognizes it live with Apple's on-device `SpeechTranscriber` and sends volatile and final results over a local WebSocket. |
| `ios/HYSFirebase` | Firebase AI Logic glue (Firebase Apple SDK 12.19.3): hybrid and cloud-only sentence models, App Check debug provider, Remote Config fetch, and a command-line check `hys-smoke`. |
| `web/core` | TypeScript library for the cloud half (no web UI): zod schemas matching the Swift JSON, the normalizer, bid comparison, confirmation email, Firestore cache, Remote Config, App Check. |
| `shared/fixtures` | Cases both sides run: spoken numbers (`spoken-numbers.json`), rate plausibility (`plausibility.json`, `gfix-rates.json`), and the synthetic walkthrough sentences used to measure the core (`hys1/`). |
| `firestore.rules`, `firebase/rules-test` | Firestore security rules and their emulator tests. |
| `remoteconfig.template.json` | Remote Config parameters with the same defaults as the code (tests check it). |

## Tests

```bash
# Swift (macOS 26+)
cd ios/HeardYouSayCore && swift test
cd ios/HYSFirebase && swift test

# TypeScript
cd web/core && npm ci && npm test && npx tsc --noEmit

# iOS app (XcodeGen 2.48, Xcode 27): unit tests in the simulator
cd ios/HeardYouSayApp && xcodegen generate && xcodebuild -project HeardYouSay.xcodeproj -scheme HeardYouSay -destination 'platform=iOS Simulator,name=<iOS 27 simulator>' test

# Firestore rules on the emulator (needs Java 21+)
cd firebase/rules-test && npm ci && npm test

# Live checks against the Firebase project (App Check debug token in a file outside the repo)
# (the web app config of your Firebase project, as JSON from the console, in firebase/web-config.json or HYS_WEB_CONFIG_FILE;
#  both stay out of the repository)
cd web/core && HYS_WEB_CONFIG_FILE=… HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live      # Auth + Firestore, no model calls
cd web/core && HYS_WEB_CONFIG_FILE=… HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live:ai   # 2 Firebase AI Logic calls
```

## Firebase

- **AI Logic.** iOS: `HybridModel(primary: .systemModel(), secondary: .geminiModel(name:))` with our Foundation Models tools. Web and evening comparison: `InferenceMode.ONLY_IN_CLOUD`. Model names come from Remote Config (`cloud_model`, `compare_model`); defaults use `gemini-3.5-flash-lite`.
- **App Check.** Debug provider in development; enforced for Firebase AI Logic and Firestore (a request without a token is refused). The debug token is registered in the project and kept out of the repository.
- **Remote Config.** `parse_mode`, `cloud_model`, `compare_model`, `cloud_enabled` (master switch), `cloud_check_every_price` (default of the homeowner's switch, `true`), `cloud_confidence_threshold`, `cloud_timeout_ms`, `device_timeout_ms`, `plausibility_rules`. Defaults live in the code; tests check the template against them on both sides.
- **Firestore.** `users/{uid}/comparisons/{sha256}` and `users/{uid}/runs/{uuid}` with anonymous Auth; a content-addressed `cache/{sha256}` (get and create only) and write-only `runs/{uuid}`. Only the pairing of line ids and counters are stored; rules refuse unknown fields, speech fields, oversized values and timestamps far from server time.
- **A document budget without Cloud Functions.** On the Spark plan there are no Functions, so the rules count: each new document under `users/{uid}` is written in one transaction with `users/{uid}/meta/quota` going up by exactly one (at most 200) and a receipt `users/{uid}/seq/{n}` naming that one document. One step pays for one document. A new anonymous account starts a new budget; the paths without Auth cannot be counted by rules at all.

## Platform findings

What we ran into while building on Firebase AI Logic and Apple's on-device models, and what we did about it.

- **`HybridModel` is gone in Firebase Apple SDK 13.x.** SDK 13.0 removed the interim Foundation Models integration (`HybridModel` and its session); the 13.x path is Apple's own `LanguageModelSession` with `GeminiLanguageModel`, which is available only on iOS 27 / macOS 27, and the device/cloud routing is then entirely the app's. The hybrid get-started page for iOS still showed `HybridModel` when we started. We stayed on **12.19.3**, the last 12.x release, which keeps `HybridModel(primary:secondary:)` with tools and guided generation on iOS 26. A spike on 13.x with the same tools worked, but gave the core nothing new, and tool calls there cost two cloud requests per sentence against one for a single guided-generation call, so the cloud check stays a single call.
- **The iOS Simulator has the Mac's model, but not the Mac's speech.** Apple Foundation Models in the simulator run on the host: an iOS 26.5 simulator on a macOS 27.2 host reported the model as available, but generation failed (the host did not load the model for the older runtime), while an iOS 27.2 simulator answered; so we test only on iOS 27.x runtimes. On-device speech recognition did not work in the iOS 27.1/27.2 simulator at all (`SpeechTranscriber` had no locales, `DictationTranscriber` reported the model as not available, on-device `SFSpeechRecognizer` failed to start). We wrote `mac/hys-bridge`: the same `SpeechTranscriber` runs on the Mac, live, and streams the text to the app over a local WebSocket.
- **Apple's safety filter refuses some ordinary job talk.** In the core measurement on synthetic walkthrough sentences, Apple Foundation Models refused 15 of 1,162 calls (1.3 %) with "may contain unsafe or sensitive content"; sentences about asbestos were refused every time. The app treats a refusal like a failed device answer: the sentence is marked with a **?**, and with the cloud check on, Gemini reads it.
- **`SpeechTranscriber` hears "haul-away" as "Holloway".** "Everything comes out, demo and haul-away, call it 1200" came through as "demo and Holloway", and in two of five early live runs the model then named one priced thing twice, giving two $1,200 lines (A came out $1,200 too high). Code now merges such a split into one line when the sentence holds exactly one amount and the item names stand next to each other (`mergeSplitCompound` in `LineBuilder.swift`, cases in `shared/fixtures/compound-items.json`). The misheard word itself stays visible in the line and in the email; we do not edit what was recognized.

## Pre-existing work

Disclosed per the official rules:

- **No code from earlier projects is in this repository.** Everything here was written during the hackathon submission period.
- The core measurement that chose the parsing approach (synthetic walkthrough sentences, on-device speech recognition runs, the "model copies the words, code computes the number" comparison) was done during the submission period in our own workspace; its synthetic sentence sets are copied into `shared/fixtures/hys1/`. To score speech recognition it used a copy of `eval/wer.ts` from our earlier project **Line by Line** (PayPal AI Hackathon, November 2026); that file stays with the measurement and is not part of this repository.
- Our contractor-side field product (Foreman+) is a different product on the other side of the table; none of its code is used.

## License

Apache-2.0. See `LICENSE`.
