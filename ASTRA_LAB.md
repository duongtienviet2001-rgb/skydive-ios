# ASTRA 0.2 — visual agent for your own iPhone

Native device transport inherited from the Apache-2.0 cell-use project; original ASTRA UI and decision policy. Not a copy of Skydive's proprietary interface, account or service. No backend operated by ASTRA.

## Build and install
Select branch `astra-v02` in Codemagic, run ASTRA 0.2 - Unsigned iOS IPA; download `.build/astra-0.2.zip`, extract `astra-lab-unsigned.ipa`, sign with your existing trusted development account and install. The old branch remains unchanged. Keep the device bundle identifier consistent if possible. This version needs an actual macOS/Xcode build and physical iPhone verification.

## Run
1. Turn on Wi-Fi, loopback VPN and Developer Mode; ensure your device is paired and the development image is prepared. Open ASTRA, start connection and select your own paired device. Both screenshots and HID readiness must be present. The local preview does not call an AI.
2. Settings: choose Gemini or OpenAI, enter your own vision-capable model ID and API key. Key is stored in Keychain; do not share it with anyone.
3. Enter a short safe goal, choose read-only or action mode and a per-session request budget, consent to image upload, start. ASTRA sends Home (or you can switch apps manually within 15 s). Stay unlocked. Returning to ASTRA or stopping ends the run. Check results in the target app.
4. First real acceptance checks: observe a non-private home or Calculator screen; ask for a Calculator operation; check that the actual Calculator displays the result. Screen frame count alone is not proof of control.

## Limits and data
- Native screen frames are real; the app sends resized JPEGs directly over HTTPS to the selected provider only during a consented session. No images are intentionally written to disk. The provider may retain data under its policies; store:false is not a zero-retention guarantee. Local OCR privacy checks and image matching are heuristics, not secure app identity detection.
- Do not use in sensitive apps, including banking, passwords, private chats or transactions. Model is instructed not to send, delete, purchase, change permissions, or enter secrets. The input validator is not a guarantee against unintended taps.
- No Skydive/ChatGPT subscription is used. Provider billing and rate limits still apply; 4–30 requests per session is configurable to bound accidental spend.
- iOS may suspend the app; background continued-processing is requested for a finite session. If re-signing changes the bundle identifier, the permitted background task ID may no longer match and only a short OS lease is used. No persistent wakeup, no hidden keepalive. Home, tap, swipe and restricted ASCII typing are implemented; non-ASCII typing, system app identity and landscape are not supported. No voice yet.
- The run stops rather than retrying uncertain input. Confirm real results yourself; HID delivery acknowledgement is not proof of an effect.
