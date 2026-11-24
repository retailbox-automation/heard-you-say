# Heard You Say

Heard You Say turns a contractor's spoken walkthrough of a job into estimate line items on the **homeowner's** iPhone, asks the questions that are still open while the contractor is in the room, and in the evening compares two contractors line by line.

There are many "voice to estimate" apps for contractors. This one sits on the other side of the table: the person who has to compare the bids.

> Status: core libraries without screens (this branch). Screens come next.

## How it works

| Step | Where | What runs |
|---|---|---|
| Contractor speaks during the walkthrough | iPhone, offline | Apple's on-device speech recognition (Speech framework). **This is not Firebase AI Logic** — it is the system API; we only use its text. |
| Each finished sentence → estimate line | iPhone, offline | Firebase AI Logic `HybridModel` with Apple Foundation Models as the primary model and our own tools `add_line_item`, `tick_checklist`, `flag_unclear`. The model copies the item and the price **words**; code turns "forty-two hundred" into 4200, checks the unit, the plausibility and the sum. |
| Something is missing or odd | iPhone | An **Ask now** card: "Tile: is material included?", "Baseboards: did you mean $8.50 a foot?" (a speech error turned "eight-fifty a foot" into "850 a foot"). |
| Weak device answer | Cloud, only if allowed | The sentence **text** (never audio) is re-read by Gemini through Firebase AI Logic — only when the device answer is weak (low confidence, price words not in the sentence, a spoken price no line accounts for, or the on-device model refused), the cloud is switched on in Remote Config and the user allows it. Without that, even the hybrid model is replaced by the on-device-only model. |
| Contractor confirms the list | iPhone | No model. Only confirmed lines can leave the phone. |
| Evening: compare two bids, draft a confirmation email | Cloud (`ONLY_IN_CLOUD`) | Gemini matches line ids of bid A and bid B and writes the email with placeholders (`{{L1}}`, `{{TOTAL}}`); every amount in the table and in the email is filled in by code from the bids. Only the pairing of line ids is cached in Firestore; the table is rebuilt from the bids on every read. |

### What never leaves the phone

- Audio. It is not stored and not transmitted.
- Sentence text, except the opt-in re-read of a low-confidence sentence.
- `CloudLine` is the only shape a line has in the cloud: item, scope, unit, price, quantity, totals — no sentence text, no sentence id. Tests on both sides (Swift and TypeScript) fail if anything else rides along, and the Firestore rules refuse unknown fields.

## Repository

| Path | What |
|---|---|
| `ios/HeardYouSayCore` | Swift package, no Firebase dependency. `HYSCore`: estimate model, spoken-number normalizer, plausibility checks, sums in cents, checklist, Remote Config defaults. `HYSTools`: the Foundation Models tools, guided-generation spans, sentence router. |
| `ios/HYSFirebase` | Firebase AI Logic glue (Firebase Apple SDK 12.19.3): hybrid and cloud-only sentence models, App Check debug provider, Remote Config fetch, and a command-line check `hys-smoke`. |
| `web/core` | TypeScript for the Web table and the cloud half: zod schemas matching the Swift JSON, the normalizer, bid comparison, confirmation email, Firestore cache, Remote Config, App Check. |
| `shared/fixtures` | Cases both normalizers run (`spoken-numbers.json`) and the synthetic walkthrough sentences used to measure the core (`hys1/`). |
| `firestore.rules`, `firebase/rules-test` | Firestore security rules and their emulator tests. |
| `remoteconfig.template.json` | Remote Config parameters with the same defaults as the code (tests check it). |

## Tests

```bash
# Swift (macOS 26+)
cd ios/HeardYouSayCore && swift test
cd ios/HYSFirebase && swift test

# TypeScript
cd web/core && npm ci && npm test && npx tsc --noEmit

# Firestore rules on the emulator (needs Java 21+)
cd firebase/rules-test && npm ci && npm test

# Live checks against the Firebase project (App Check debug token in a file outside the repo)
cd web/core && HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live      # Auth + Firestore, no model calls
cd web/core && HYS_APPCHECK_DEBUG_TOKEN_FILE=… npm run live:ai   # 2 Firebase AI Logic calls
```

## Firebase

- **AI Logic.** iOS: `HybridModel(primary: .systemModel(), secondary: .geminiModel(name:))` with our Foundation Models tools. Web and evening comparison: `InferenceMode.ONLY_IN_CLOUD`. Model names come from Remote Config (`cloud_model`, `compare_model`); defaults use `gemini-3.5-flash-lite`.
- **App Check.** Debug provider in development; enforced for Firestore. The debug token is registered in the project and kept out of the repository.
- **Remote Config.** `parse_mode`, `cloud_model`, `compare_model`, `cloud_enabled`, `cloud_confidence_threshold`, `plausibility_rules`.
- **Firestore.** `users/{uid}/comparisons/{sha256}` and `users/{uid}/runs/{uuid}` with anonymous Auth; a content-addressed `cache/{sha256}` (get and create only) and write-only `runs/{uuid}`. Only the pairing of line ids and counters are stored; rules refuse unknown fields, speech fields, oversized values and timestamps far from server time.

## Pre-existing work

Disclosed per the official rules:

- **No code from earlier projects is in this repository.** Everything here was written during the hackathon submission period.
- The core measurement that chose the parsing approach (synthetic walkthrough sentences, on-device speech recognition runs, the "model copies the words, code computes the number" comparison) was done during the submission period in our own workspace; its synthetic sentence sets are copied into `shared/fixtures/hys1/`. To score speech recognition it used a copy of `eval/wer.ts` from our earlier project **Line by Line** (PayPal AI Hackathon, November 2026); that file stays with the measurement and is not part of this repository.
- Our contractor-side field product (Foreman+) is a different product on the other side of the table; none of its code is used.

## License

Apache-2.0. See `LICENSE`.
