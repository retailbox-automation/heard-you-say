# Heard You Say

Heard You Say turns a contractor's spoken walkthrough of a job into estimate line items on the **homeowner's** iPhone, asks the questions that are still open while the contractor is in the room, and in the evening compares two contractors line by line.

There are many "voice to estimate" apps for contractors. This one sits on the other side of the table: the person who has to compare the bids.

> Status: core libraries, the iOS walkthrough screen (`ios/HeardYouSayApp`) and the Mac speech bridge for the demo. The bid comparison screen comes next.

## How it works

| Step | Where | What runs |
|---|---|---|
| Contractor speaks during the walkthrough | iPhone, offline | Apple's on-device speech recognition (Speech framework). **This is not Firebase AI Logic** — it is the system API; we only use its text. |
| Each finished sentence → estimate line | iPhone, offline | Apple Foundation Models through Firebase AI Logic with our own tools `add_line_item`, `tick_checklist`, `flag_unclear` (`parse_mode = tools_span`, the variant the core measurement chose). The model copies the item and the price **words**; code turns "forty-two hundred" into 4200, checks the unit, the plausibility and the sum. |
| Something is missing or odd | iPhone | An **Ask now** card: "Tile: is material included?", "Baseboards: did you mean $8.50 a foot?" (a speech error turned "eight-fifty a foot" into "850 a foot"). A rate outside its range is never shown as a line: cheap work has tighter ranges by keyword (paint, trim, underlayment, house wrap…), so "a hundred and fifty a square foot" for paint becomes "did you mean $1.50?". |
| Questionable sentence | iPhone | Code finds the reasons to doubt an answer — the on-device model failed, a heard price no line took, price words not in the sentence, low confidence, an unclear item, an implausible rate — and marks the sentence with a **?**; a heard price nobody took becomes "$8,500: what is it for?". |
| "Check prices in the cloud" (**on** by default, the homeowner can switch it off) | Cloud, only while the switch is on | Every sentence with a number, and every questionable one, is read again by Gemini through Firebase AI Logic (one request, JSON schema). A weak device answer is replaced by a better cloud answer; a confident one is compared, and a disagreement becomes an Ask-now card ("Vanity: $4,200 or $450?"). The phone's answer is shown first; the check gives up after `cloud_timeout_ms`. While the switch is off, the on-device-only model is used and no cloud model is called for a sentence. |
| Contractor confirms the list | iPhone | No model. Only confirmed lines, plus the names of items still open, go into the evening comparison. |
| Evening: compare two bids, draft a confirmation email | Cloud (`ONLY_IN_CLOUD`) | Gemini matches line ids of bid A and bid B and writes the email with placeholders (`{{L1}}`, `{{TOTAL}}`); every amount in the table and in the email is filled in by code from the bids. Only the pairing of line ids is cached in Firestore; the table is rebuilt from the bids on every read. |

The demo runs in the iOS Simulator on a Mac (deployment target iOS 26.0, tested in the iOS 27 simulator; the on-device model needs Apple Intelligence). In the simulator, speech is recognized on the Mac by `mac/hys-bridge` and streamed to the app.

### Data flow

- With "Check prices in the cloud" on (the default), the text of each sentence that contains a number is read again by Gemini through Firebase AI Logic. With it off, the walkthrough sends no AI requests (test: 0 cloud calls on 7 sentences; live run: 0 cloud calls on 15 sentences, while the same log shows 12 cloud calls with the switch on). The evening comparison still makes one Gemini call, with item names and units only.
- Audio: on an iPhone the app hands microphone buffers to Apple's on-device `SpeechAnalyzer` and to nothing else in this code; the parser works on the recognized text. In the simulator the recognized text comes from the Mac speech bridge (`mac/hys-bridge`).
- `CloudLine` is the only shape a line has in the evening comparison: item, scope, unit, price, quantity, totals — no sentence text, no sentence id. Tests on both sides (Swift and TypeScript) fail if anything else rides along, and the Firestore rules refuse unknown fields.

## Repository

| Path | What |
|---|---|
| `ios/HeardYouSayCore` | Swift package, no Firebase dependency. `HYSCore`: estimate model, spoken-number normalizer, plausibility checks, sums in cents, checklist, Remote Config defaults. `HYSTools`: the Foundation Models tools, guided-generation spans, sentence router. |
| `ios/HeardYouSayApp` | The iOS app (SwiftUI, iOS 26): the walkthrough screen (the contractor's sentences, the lines they became, Ask-now cards, a "?" on questionable lines, who answered each line), the "Check prices in the cloud" switch, the confirm list, and two live inputs: the iPhone microphone through `SpeechAnalyzer` + `SpeechTranscriber`, and the Mac speech bridge for the simulator. XcodeGen spec `project.yml`; the Firebase config is copied in at build time from outside the repo (`HYS_FIREBASE_PLIST`). |
| `mac/hys-bridge` | Mac helper for the demo: plays a walkthrough recording muted, recognizes it live with Apple's on-device `SpeechTranscriber` and sends volatile and final results over a local WebSocket. |
| `ios/HYSFirebase` | Firebase AI Logic glue (Firebase Apple SDK 12.19.3): hybrid and cloud-only sentence models, App Check debug provider, Remote Config fetch, and a command-line check `hys-smoke`. |
| `web/core` | TypeScript for the Web table and the cloud half: zod schemas matching the Swift JSON, the normalizer, bid comparison, confirmation email, Firestore cache, Remote Config, App Check. |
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
cd web/core && HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live      # Auth + Firestore, no model calls
cd web/core && HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live:ai   # 2 Firebase AI Logic calls
```

## Firebase

- **AI Logic.** iOS: `HybridModel(primary: .systemModel(), secondary: .geminiModel(name:))` with our Foundation Models tools. Web and evening comparison: `InferenceMode.ONLY_IN_CLOUD`. Model names come from Remote Config (`cloud_model`, `compare_model`); defaults use `gemini-3.5-flash-lite`.
- **App Check.** Debug provider in development; enforced for Firestore. The debug token is registered in the project and kept out of the repository.
- **Remote Config.** `parse_mode`, `cloud_model`, `compare_model`, `cloud_enabled` (master switch), `cloud_check_every_price` (default of the homeowner's switch, `true`), `cloud_confidence_threshold`, `cloud_timeout_ms`, `device_timeout_ms`, `plausibility_rules`. Defaults live in the code; tests check the template against them on both sides.
- **Firestore.** `users/{uid}/comparisons/{sha256}` and `users/{uid}/runs/{uuid}` with anonymous Auth; a content-addressed `cache/{sha256}` (get and create only) and write-only `runs/{uuid}`. Only the pairing of line ids and counters are stored; rules refuse unknown fields, speech fields, oversized values and timestamps far from server time.
- **A document budget without Cloud Functions.** On the Spark plan there are no Functions, so the rules count: each new document under `users/{uid}` is written in one transaction with `users/{uid}/meta/quota` going up by exactly one (at most 200) and a receipt `users/{uid}/seq/{n}` naming that one document. One step pays for one document. A new anonymous account starts a new budget; the paths without Auth cannot be counted by rules at all.

## Pre-existing work

Disclosed per the official rules:

- **No code from earlier projects is in this repository.** Everything here was written during the hackathon submission period.
- The core measurement that chose the parsing approach (synthetic walkthrough sentences, on-device speech recognition runs, the "model copies the words, code computes the number" comparison) was done during the submission period in our own workspace; its synthetic sentence sets are copied into `shared/fixtures/hys1/`. To score speech recognition it used a copy of `eval/wer.ts` from our earlier project **Line by Line** (PayPal AI Hackathon, November 2026); that file stays with the measurement and is not part of this repository.
- Our contractor-side field product (Foreman+) is a different product on the other side of the table; none of its code is used.

## License

Apache-2.0. See `LICENSE`.
