# SilentHelp for iPhone — Design

Date: 2026-12-23 · Status: approved 2026-12-23 · Scope: Part 1 (app + friend-check shortcut), Part 2 (keyboard), Part 3 (voice agent, Find care, Weekly care, Wearables — user asked 2026-12-23 to build these fully in this round, see §6.9).

## 1. Intent

SilentHelp already detects crisis/burnout signals on the Mac (menu-bar agent) and web. Phones are where teens actually talk, so SilentHelp needs to live there.

Two jobs on the phone:

1. **Help a friend.** A friend texts you something worrying. SilentHelp notices, notifies you ("Nehanth might be going through something — want help with what to say?"), and coaches your reply, with crisis resources you can pass on.
2. **Catch yourself.** While you type something like "kms" in any app, a quiet strip in the SilentHelp keyboard asks "Hey, do you want to send this?" — but only when it reads as real, not a joke.

The *why* behind the design: it must not be annoying. Context matters as much as keywords — joking vs serious, talking about a movie vs about yourself. A tool that pops up on every "kms this test 💀" gets uninstalled.

## 2. Goals

- Works on **iPhone 11 and newer** (tested on the founder's iPhone 15 Pro Max).
- Friend-check: incoming iMessage/SMS → analyzed automatically → notification only when it's real.
- Keyboard: on-device check of what you type, quiet strip above the keys, never a blocking popup.
- Jokes don't interrupt, but **repeated jokes add up** over days into a gentle check-in ("you've said this a lot lately — you good?"). Applies to both the keyboard (your own messages) and friend-check (per friend).
- Detection and context run **on the phone**. Nothing leaves the device unless the user opts in.
- Setup = **tap one iCloud link to add the shortcut + one guided ~20-second automation step** (Apple doesn't allow a link to create an automation; confirmed user choice, option 1). Share-sheet ("Share → SilentHelp") always works as a fallback for anyone who skips setup.

## 3. Non-goals

- Tab-switching and typing-rhythm signals (Mac/web only — explicitly excluded by the user).
- WhatsApp, Instagram, Snapchat, Discord. Shortcuts' Message trigger only covers iMessage/SMS.
- Blocking the Send button. The keyboard can warn; it cannot stop Messages from sending.
- Screen Time / late-night phone-use signals (needs Apple's Family Controls approval — later).
- Account sync / dashboard sync with the web app in v1.
- Android.

## 4. Anti-goals (fails even if it "works")

- Popping up on obvious jokes or movie/game talk.
- Sending a friend's text, or the user's typing, off the phone without explicit opt-in.
- Setup longer than link + one guided step.
- Sending anything to anyone automatically. Escalation is always drafted; the user hits send (same rule as Mac/web).
- Claiming to diagnose. App Store copy stays "support," not "clinical."

## 5. Approaches considered

| Approach | Trade-off | Verdict |
|---|---|---|
| **Native Swift app** (SwiftUI + App Intents + keyboard extension, shared Swift detection package) | Swift-only; detection must be ported from Python | **Chosen** — the only way to get a Shortcuts action and a keyboard |
| React Native / Expo | Shortcuts action and keyboard must still be native Swift → two languages | Rejected |
| Web app / PWA on home screen | Can't receive Shortcut input, can't be a keyboard | Rejected |

Setup options considered: (1) link + one guided automation step — **chosen**; (2) link only, share-sheet each time — kept as fallback; (3) keyboard only — kept as Part 2, not the only path.

Deep "is this serious?" check: on-device Apple Intelligence where available, server opt-in elsewhere — **chosen** (user requirement: must work on iPhone 11).

## 6. Design

### 6.1 Project layout

One Xcode project, `ios/SilentHelp/`, in this repo:

- **SilentHelpCore** (local Swift package) — detection engine, context rules, joke/trend tracker, crisis resources. Shared by every target; later reusable by the Mac agent.
- **SilentHelp app** (SwiftUI) — setup, Help-a-Friend coaching, history, settings.
- **App Intent "Check with SilentHelp"** — lives in the app target (runs in background, `openAppWhenRun = false`). Input: message text, optional sender name.
- **SilentHelpKeyboard** (keyboard extension) — no Full Access.

Minimum iOS: **17** (needed for "Run Immediately" automations and modern App Intents; iPhone 11 supports it).

### 6.2 Detection on the phone (all devices)

Python stays the **source of truth**. Port, don't redesign:

- `layer1.py` (keyword DB, fuzzy/typo pass, benign spans) and `context_signals.py` (joke vs serious, external topic, conversation history rules) → Swift in SilentHelpCore.
- A build script (`ios/tools/export_layer1.py`) exports the DB files (`layer1_db/*.json`, ~112 KB) and the compiled pattern sources into one JSON bundle the Swift engine loads. Regexes use `NSRegularExpression`.
- **Parity target** *(builder's call)*: Python on the Mac, with `/usr/share/dict/words` (used by the typo pass) bundled into the export so iOS behaves the same.
- **Parity test:** `tests/detection/eval_set.json` (181 items) runs through both engines; Swift must match Python's level on every item. CI-style script in `ios/tools/`.
- **Safety rules carry over unchanged** (from `context_signals.py`): when unsure lean serious; a joke can lower but never erase an explicit self-harm term; jokes never lower plan/means/timeline/goodbye/"not joking"; a "jk"/"nvm" after a disclosure is a warning sign.

**Fix before porting (Python first, then Swift inherits it):** "i would kms then watch this movie" currently scores **tier-3 / level 4**. Add media/activity context ("then watch this movie", "this episode", "this game") as an external-topic joke marker so it lands at level 1 (logged, no popup). Add it and similar cases to `eval_set.json`.

### 6.3 Deep check (tiered by phone)

- **iPhone 15 Pro and newer:** Apple's on-device Foundation Models do the "is this serious?" judgment and draft coaching replies, using prompts ported from `detection.py` and `helper.py`.
- **Older phones:** rules-only by default. Settings toggle "Smarter checks (uses SilentHelp server)" sends the text to `/classify` and `/api/helper` on Render. Backend changes in scope *(builder's call)*: `/classify` accepts a `history` array; both endpoints get per-IP rate limiting. The phone combines the server answer with its own rules using the same raise/lower rule as above. Off by default; the toggle says plainly that the text leaves the phone.
- **Offline / model unavailable:** rules decide; coaching uses the safe templates from `helper._fallback`. Never goes silent.
- **How rules and model combine** *(builder's call, approved in review)*: the deep check runs only when rules score ≥ 1. The model may **raise** any level. It may **lower** a level only when the rules found no real risk signal (plan, means, timeline, goodbye, "not joking", earlier disclosure) and the hit is not tier-3. A model error or safety refusal means **use the rules' level**, not "jump to high": the rules are already the safety floor, and a refusal on self-harm text is expected, so treating it as high would make it annoying. The parity test checks the rules engine only; model behavior gets its own small eval set.

### 6.4 Help-a-Friend flow

1. Text arrives → automation runs "Check with SilentHelp" with the message (and sender, when the trigger provides it).
2. Engine scores it, using that sender's recent history (kept on-device, 24h rolling) so "jk" after a disclosure still counts.
3. Decision:
   - level ≤ 1 or clear joke → no notification; logged to the joke tracker.
   - level 2–3 → gentle notification: "{Name} might be going through something. Want help with what to say?"
   - tier-3 / level 4 → urgent notification, with crisis resources on tap.
4. Tap → Help-a-Friend screen: what to say (2–3 reply suggestions, copy with one tap), what not to say, crisis resources (988, Crisis Text Line 741741) and an "involve a trusted adult" draft the user sends themselves.
5. Cooldown: one notification per sender per 90 s (matches Mac agent).

**Data rule:** history/logs store category/level/time only. *Exception (builder's call):* the last messages per sender are kept as raw text for 24 h, on-device only, with iOS complete file protection, because the context rules re-read earlier messages ("jk" after a disclosure). Never synced, never sent anywhere unless "Smarter checks" is on. Deleted with "Delete everything".

### 6.5 Keyboard (Part 2)

- Normal QWERTY keyboard with a strip above the keys. Runs SilentHelpCore rules on the current text field as the user types (debounced). The keyboard only sees the field being typed in, not the conversation.
- Joke/low → nothing shown. Real signal (plan, means, goodbye, "not joking", tier-3 without a joke context) → strip: "Hey, do you want to send this?" with **Talk to SilentHelp** (opens app via the strip) and **I'm joking**.
- "I'm joking" is remembered per phrase pattern, so the same style stops triggering — except tier-3 means/plan/goodbye, which always show.
- Level 3 without a listed signal (e.g. "i feel worthless and hopeless") → softer strip: "Rough day? SilentHelp's here." Level 2 → nothing. *(builder's call)*
- "Talk to SilentHelp" can't open the app from a keyboard without Full Access (no supported API), so the strip expands in place: crisis resources (988, 741741) and a line to open SilentHelp. *(builder's call)*
- **No Full Access**, so the keyboard keeps its own joke counter in its own sandbox and shows the gentle check-in itself in the strip. (Without Full Access it cannot share data with the app; accepted trade-off for trust.)
- No Foundation Models in the keyboard (extension memory limits); rules only.

### 6.6 Repeated jokes → gentle check-in

Trend gate (L4 logic, ported): joke-level hits counted per day. When they cross a threshold over a rolling window (start: ≥1 joke-hit on 5 of the last 7 days — tune later), show a gentle check-in. For the keyboard: about yourself. For friend-check: about that friend ("Nehanth has joked about this a lot this week — might be worth checking in"). Never urgent from jokes alone.

### 6.7 Setup screen

1. "Add the shortcut" → iCloud shortcut link (one action: Check with SilentHelp).
2. "Turn it on" → short looping video + 4 steps: Shortcuts → Automation → New → Message → Run "Check with SilentHelp" → Run Immediately.
3. "Test it" → ask a friend to text "test silenthelp" (or send one to yourself); the app shows ✓ when the intent first runs.
4. Optional: "Add the keyboard" (Settings → Keyboards). Skippable.

The screen re-shows from Settings if the intent hasn't run in 7 days.

**Must verify on device first:** whether iOS 17+/26's Message trigger allows *any sender*. If not, the guided step picks contacts (multiple allowed in one automation), with the "message contains a space" variant as a documented alternative (misses one-word texts).

### 6.8 Look and screens (user's UI spec, 2026-12-23 — phone app only; web/Mac unchanged)

- **Palette:** pure black `#000000` + SilentHelp blue `#007aff`. No slate grey `#8a9aaa`, no gold/amber glows, no quiz.
- **Background:** full-bleed blurred SilentHelp blue-brain image (blur ≈12, scale 1.1) under a black 45% overlay. Screens are transparent so it shows through.
- **Type:** Helvetica Now Var if licensed/bundled, else Helvetica Neue. White primary, white 60% secondary, uppercase kickers 11pt, tracking 0.22em, `#7a93ad`. No italic serif headings.
- **Glass:** iOS 26 → native Liquid Glass (`.glassEffect`); iOS 17–25 → `.ultraThinMaterial` + white 1% fill + inner top highlight + gradient hairline border (white 45%→15%→0→0→15%→45%). Radii: cards 32, launcher tiles 24, pills/buttons capsule. Selected state: white 12% fill, brighter border (60%/25%).
- **Primary buttons:** `#007aff`, blue glow (y6, blur 24, 35%), capsule, min height 46. Focus ring blue 80% + 3pt 25% halo.
- **Motion:** staggered fade-up (opacity 0→1, y 16→0, 0.5 s, ease-out curve 0.22,1,0.36,1); off when Reduce Motion is on.
- **Chrome:** no sidebar. Top bar = compact menu button, screen title, small glass `ON-DEVICE` status pill. 24pt side/bottom padding, safe-area top.

Screens:
1. **Dashboard** — greeting, glass Mental Battery card, glass metrics card, 2-column launcher grid: Voice agent, Help a Friend, Check text, Find care, Weekly care, Wearables. (No tab-switching/typing-rhythm metrics.)
2. **Check text** + **incoming result** (what the shortcut's notification opens) — glass input/result cards with pill tags: `FUNNY / JOKING` (blue), `SERIOUS · URGENT` (soft red). Serious/urgent popup has a blue **Draft in Messages** button (opens a draft via `sms:` / MessageUI compose; never sends). Once dismissed, stays dismissed.
3. **Help a Friend** — glass input + coaching card (§6.4).
4. **Voice agent** — 64pt circular glass mic with radial blue glow, "Speak replies" pill toggle, Stop, chat bubbles (blue = user, white glass = bot), typed fallback. Must tell joking from serious (same engine). Built in this round (§6.9).
5. **Find care, Weekly care (7-day grid + summary + `sms:` draft), Wearables (missing days shown as unknown), Trusted-adult draft** — glass cards. All built in this round (§6.9).

Also: Setup, Settings (smarter checks toggle, notification style, delete everything), Crisis resources — same glass system.

**Mental Battery on phone** *(builder's call — no tab-switching/typing-rhythm here)*: 0–100 from the last 7 days: starts at 80; −4 per moderate+ self event (keyboard/check text/voice), −2 per joke-level self hit, +/− up to 10 from Weekly care completion, and −10 when wearable sleep averages < 6 h. Shown with "based on" chips so users can see the sources. Metrics card: check-ins this week, friend alerts this week, days logged.

**Handoff:** the shortcut passes text to the App Intent in the background (§6.4). No `#incoming=` URL handoff — text never goes into a URL.

### 6.9 Part 3 features (honest framing from `static/explore/next/` carries over)

- **Voice agent:** push-to-talk only (no always-listening). On-device speech recognition (`SFSpeechRecognizer`, `requiresOnDeviceRecognition = true`); if the phone can't do on-device recognition, the mic is disabled and the typed input is used. Each transcript runs through SilentHelpCore → tag `FUNNY / JOKING` or `SERIOUS · URGENT` (or none) on the bubble; serious/urgent shows the crisis popup. Replies: Foundation Models (15 Pro+) with `chat.py` CHAT_SYSTEM_PROMPT; else server `/api/chat` if Smarter checks on; else fixed guided prompts from the web prototype ("Reflect on your day", "Prepare for your appointment", "Review an agreed goal"). "Speak replies" uses `AVSpeechSynthesizer`. Transcript isn't saved after the screen closes.
- **Find care:** city/ZIP + "what to search for" (Therapists serving adolescents / General therapists / Community mental-health centers). Builds external searches (findtreatment.gov and Psychology Today) and an Apple Maps search; does **not** claim verified therapists or availability. Includes "questions to ask" (cost, insurance, age, telehealth, wait time). ZIP stays on the phone except inside the opened search URL (said plainly).
- **Weekly care:** user enters up to 3 agreed care-plan goals; 7-day grid, each cell cycles done / partial / missed / unknown (default unknown). Summary text ("Done 4, partial 1, unknown 2") + optional note; "Share" opens `sms:` draft or share sheet. Never auto-shares.
- **Wearables:** opt-in HealthKit read of sleep, steps, resting heart rate for the last 7 days. Each value shows its source; days with no data show "unknown," never zero. Feeds Mental Battery only via sleep. If HealthKit can't be enabled with free signing, fall back to CSV import (date,sleep_hours,steps,resting_hr) like the web prototype.
- **Trusted-adult draft:** contact picker or typed number; prefilled message from `/api/escalation/draft` copy; opens Messages compose; user sends.

## 7. Constraints

- Apple: links can't create automations; Message trigger is iMessage/SMS only; keyboard can't block Send; keyboards without Full Access have no network or shared container.
- Foundation Models only on Apple Intelligence devices (iPhone 15 Pro+).
- Distribution to other people requires an Apple Developer account ($99/yr) for TestFlight/App Store. A free account installs on the founder's own phone (re-sign every 7 days).

**Distribution v1** *(builder's call; user didn't pick)*: founder's own iPhone via free signing while building; move to TestFlight ($99/yr account) once it works. Nothing that would fail App Store review (no private APIs).

- Project generation: no Homebrew on this Mac; XcodeGen is used as a downloaded release binary.
- Brain background image: no still exists in the repo; take a frame from `static/video/hero.mp4`, confirm with the founder on device.

## 8. Left to the builder

Folder/file naming inside `ios/`, Swift concurrency style, exact debounce timing, notification copy polish, video production for setup, how the exporter serializes patterns, test harness shape — as long as the parity test and the rules above hold.
