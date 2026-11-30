# As Fate Would Have It

The app was called Moonlit; the server, its Railway address and the `x-moonlit-key` header keep that name.

A SwiftUI iOS app where people chat with five AI psychic characters for fun. Readings come from a small Node server that holds the Claude API key and streams replies from Claude (`claude-opus-5-5`) back to the app.

```
iPhone app ──► Moonlit server (holds the key, limits use) ──► Claude
```

## Run it locally

1. Start the server:

   ```bash
   cd server
   npm install
   ANTHROPIC_API_KEY=sk-ant-... npm run dev
   ```

   It listens on `http://localhost:8787`. Check it with `curl localhost:8787/health`.

2. Open `AsFate.xcodeproj` in Xcode 26 and run the **AsFate** scheme on an iPhone simulator (iOS 17+). The simulator reaches your Mac's `localhost`, so live readings work right away.

If the server isn't running, the app shows a "Can't reach the reading server" banner. Clear the server address in Settings to use demo mode with pre-written replies.

For readings for two, accounts and friends the local server also needs Postgres. With Postgres running on your Mac:

```bash
createdb asfate_dev
```

then start the server with `DATABASE_URL=postgres://localhost/asfate_dev` as well. Without it those features answer "not available" and everything else works.

## Run it against the Railway server

The app talks to the server at `https://moonlit-server-production.up.railway.app` unless told otherwise, so a fresh install is already pointed at it. That address is `ReadingClient.defaultServerURL`.

**What is on Railway** (project `psychic-app`, environment `production`):

| Service | What it is |
| --- | --- |
| `moonlit-server` | The server in `server/`. It is connected to this GitHub repo and redeploys on every push to `main`. Railway runs `npm start` and checks `/health`. |
| `Postgres` | The database for readings for two, accounts, friends and push tokens. The server creates its tables on startup. |

**Variables on `moonlit-server`** (Railway dashboard → the service → Variables). Changing one redeploys the server.

| Variable | Set? | Needed for |
| --- | --- | --- |
| `DATABASE_URL` | Yes: `${{Postgres.DATABASE_URL}}`, a reference that follows the database | Readings for two, accounts, friends, push |
| `PUBLIC_URL` | Yes: the server's own address | Invite links |
| `ANTHROPIC_API_KEY` | **No. Add it.** | Every reading. Without it solo readings answer "unavailable" and a reading for two waits on "is reading the signs…" |
| `DRAW_SECRET` | **No. Add it** (`openssl rand -hex 32`) | Card spreads that survive a redeploy |
| `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY` | No | Revoking Sign in with Apple when an account is deleted |
| `APNS_KEY_ID`, `APNS_PRIVATE_KEY` | No | Push notifications |
| `PAIRS_REQUIRE_ACCOUNT` | No | Set to `1` once a build with sign-in is released |

**Check the server is up:**

```bash
curl https://moonlit-server-production.up.railway.app/health
```

It answers `{"ok":true,...}`. The server's log (Railway dashboard → the service → Deployments → the latest one) lists on startup anything that is switched off because a variable is missing.

**Point the app at it:**

1. Run the **AsFate** scheme from Xcode on a simulator or phone.
2. Open **Settings** (the gear on the home screen). The first row shows the connection: "Connected · live readings are on", or "Can't reach this server".
3. If the address isn't the Railway one, tap **Use online server**. **Use local server (this Mac)** switches to `http://localhost:8787`.
4. Tap **Check connection** to test it again.

**Try a reading for two on it:** tap **Read with a friend** on the home screen, draw a card, and send the invitation. In a debug build, the sign-in sheet has **Debug: carry on without signing in**, because the simulator has no Apple Account; a release build needs the Apple variables above. To play the friend without a second phone, open the invite link in a browser to see the code, or join from a terminal:

```bash
curl -X POST https://moonlit-server-production.up.railway.app/v1/pairs/<CODE>/join -H 'content-type: application/json' -H 'x-device-id: a-second-phone' -d '{"userName":"Ben"}'
```

The app's screen changes to both cards within a few seconds, and to the reading once `ANTHROPIC_API_KEY` is set.

**Sign in with Apple and push** only work in a build signed with your team, on an app ID with both capabilities turned on, with the matching variables on the server. Neither can be exercised in the simulator.

## Features

### Onboarding
A questionnaire-style first run (`AsFate/Views/Onboarding/`):

1. Welcome screen with a sample reading
2. Goal: "What's on your mind lately?"
3. What's making it hard (multi-select)
4. First name and star sign
5. A short "Reading your stars…" moment
6. **Try it:** tap 3 face-down tarot cards for past, present and future
7. The spread, a matched psychic (picked from the goal) and a shareable image. The psychic's reading of the spread starts loading as soon as the cards are drawn (`AppState.startTeaser`): without Fate+ the first message is readable and the rest is shown blurred, and the button reads "Read Selene's full reading". If the reading fails, the card meanings are shown instead
8. A paywall personalised for each user (closable), with real StoreKit 2 purchases

Finishing opens the matched psychic's chat with that same reading (it isn't fetched twice). Without Fate+ the blurred part stays locked there, under **Unlock {psychic}'s reply**; Fate+ reveals it in place. Settings has **Replay onboarding**.

### Personalised paywall
The paywall at the end of onboarding is built from the user's own answers instead of a generic feature list:

- Their matched psychic's photo, with a line in that psychic's voice about their goal ("Darling, I've barely begun with your love life. Stay a while.").
- A headline with their name: "Alex, keep Selene on call".
- The three cards they just drew, with "Up next: Selene reads all three for you."
- Benefits that name their psychic, their topic and that psychic's ritual, then the other four psychics.
- The price under the button ("Free for 3 days, then $29.99/year. Cancel anytime."), taken from the App Store in the user's currency. The trial is only offered to people who can still get it.

The second-person topic for each goal is `yourTopic` in `OnboardingCatalog.goals`; the voice lines and ritual benefits are in `PaywallView.swift`. The made-up review was removed: Apple rejects apps that show invented reviews.

### Free messages and locked replies
Without Fate+ you get **3 free messages a day** (`AppState.freeMessagesPerDay`). The onboarding reading and the first question about the card of the day don't count. Rituals and suggested questions do.

- When 1 or 0 free messages are left, a line above the input says so ("No free messages left today · your next reply will be locked · **Go unlimited**").
- A message sent after that is **not sent to the server**: the psychic reads it and types as usual, but what arrives is a **blurred** stand-in bubble with a lock, and an **Unlock {psychic}'s reply** button opens the paywall. The real reply is fetched and typed out once Fate+ is unlocked, so a locked reply costs nothing.
- Once the locked reply has arrived, the input is replaced by "You've used today's 3 free messages. More tomorrow, or unlock unlimited readings now." So at most one reply a day is locked. The limit resets the next day.
- If the reply fails, the free message is given back and nothing is locked.
- The paywall opened from a locked reply says "Read Selene's reply", with a line in the psychic's voice ("Your answer is waiting under the moonlight, darling.").
- Settings shows the free messages left, **Restore purchases** and, with Fate+, **Manage subscription**. Debug builds add **Debug: reset Fate+ and free messages**.
- The limit is kept on the phone, so reinstalling resets it. Enforce it on the server (per device and per subscription) once purchases are real.

### Fate+ subscriptions (StoreKit 2)
`AsFate/Store.swift` loads the products, buys and restores them, and listens for renewals, refunds and Ask to Buy approvals. `AppState.isPlus` follows the App Store's verified entitlements, checked at launch and on every change; when a subscription ends, Fate+ turns off again.

| Product ID | Plan |
| --- | --- |
| `com.jakubkaczmarski.asfate.plus.yearly` | $29.99/year with a 3-day free trial |
| `com.jakubkaczmarski.asfate.plus.weekly` | $4.99/week |

- **Mock purchases (on for now):** while `Store.mockPurchases` is `true`, nothing goes through StoreKit. In every build, TestFlight included, the paywall button turns Fate+ on for free, and Settings shows **Turn off Fate+ (test build)** instead of Manage subscription. Purchase events are still tracked, with `mock=true`. Set it to `false` once the products exist in App Store Connect.

- **Test purchases:** run the **AsFate** scheme from Xcode. The shared scheme uses `AsFate.storekit`, so purchases, trials, renewals and refunds work locally without App Store Connect and nothing is charged. Use **Debug → StoreKit → Manage Transactions** in Xcode to refund or expire them.
- **Launched outside Xcode** (for example with `simctl`), StoreKit has no products. The paywall then shows the default prices, and debug builds unlock Fate+ locally when you tap the button (`debugPlus`; cleared by the debug reset). Release builds never do this: they say the purchase isn't available.
- **Before release:** create a subscription group "Fate+" with both products in App Store Connect, using the same IDs, prices and trial. Then test once with a Sandbox account on a real device.

### Analytics
Funnel events go to [TelemetryDeck](https://telemetrydeck.com) (`AsFate/Analytics.swift`), which collects no personal data, so no consent banner is needed. **Setup:** create an app in TelemetryDeck and paste its App ID into `Analytics.appID`. Until then nothing is sent, and debug builds print each event to the Xcode console (`[analytics] Paywall.shown …`). Debug builds send in test mode, so they don't mix with real users.

| Event | When | Parameters |
| --- | --- | --- |
| `Onboarding.stepViewed` | Each onboarding screen | `step` (`0_welcome` … `7_paywall`), `goal` |
| `Onboarding.completed` | Leaving onboarding | `goal`, `psychic`, `painCount` |
| `Onboarding.teaserShown` | The first reading appeared on the result screen | `psychic`, `parts`, `locked` (bubble counts) |
| `Paywall.shown` / `planSelected` / `ctaTapped` / `restoreTapped` | Paywall actions | `source`, `psychic`, `goal`, `plan`, `trialEligible` |
| `Paywall.dismissed` | Close or "Not now" | the above, plus `how` and `seconds` |
| | `source` is `onboarding`, `lockedReply`, `limitBar`, `freeHint` or `settings` | |
| `Paywall.productsUnavailable` | The App Store returned no products | as `Paywall.shown` |
| `Purchase.trialStarted` / `Purchase.completed` | A verified yearly trial / any other purchase | paywall parameters, `productID`, `seconds` |
| `Purchase.cancelled` / `Purchase.pending` / `Purchase.failed` | The purchase sheet was closed, waits for approval, or failed | paywall parameters, `seconds`; `reason` on failures |
| `Purchase.restored` | Restore finished | `source`, `found`; `reason` on failures |
| `Purchase.subscriptionEnded` | Fate+ was on and the entitlement is gone (expired, refunded) | |
| `Chat.firstMessageSent` | The first message ever | as `Chat.messageSent` |
| `Chat.messageSent` | Every message | `psychic`, `messageInVisit`, `ritual`, `live`, `daysSinceInstall` |
| `Chat.visitStarted` | New thread or a welcome back after 6 h | `psychic`, `returning` |
| `Chat.replyLocked` | A locked stand-in was shown after the free messages ran out | `psychic` |
| `App.activeDay` | Once per calendar day the app is opened | `daysSinceInstall`, `week` |
| `Daily.cardRevealed` | Turning the card of the day | `streak` |
| `Daily.morningMessagesAnswered` | The notification permission answer | `granted` |

**Every event** also carries the user's onboarding answers and a few counters (`Analytics.context`): `goal`, `pains` (sorted IDs, such as `overthink,signals`), `painCount`, `sign`, `psychic`, `onboardingVersion`, `isPlus` and `paywallViews`. So any event can be split by them. For example, filter `Purchase.trialStarted` by `pains` to see which answers convert best, or break `Paywall.shown → Purchase.trialStarted` down by `source` to see which paywall sells. Bump `Analytics.onboardingVersion` whenever you change the onboarding or paywall, so you can compare conversion before and after. Successful purchases also send TelemetryDeck's built-in purchase signal, which fills its revenue and trial dashboards.

Day 1 and day 7 retention are the share of installs that send `App.activeDay` with `daysSinceInstall` 1 and 7. Messages per visit come from the highest `messageInVisit`. Never add names, questions or chat text as parameters.

### Five distinct psychics
Each psychic has a character bible as markdown files in `server/psychics/<id>/`: backstory, voice, reply length, catchphrases, things they never say, quirks, opinions of the other four, and example replies, plus any extra documents you add (lore, beliefs, memories). Change a personality there and restart the server; the app doesn't need an update. The format is in [server/psychics/README.md](server/psychics/README.md).

| Psychic | Voice | Ritual (button in the chat) |
| --- | --- | --- |
| Madame Selene | Slow, lyrical, romantic | **Read tonight's moon**: the real moon phase, calculated on the phone |
| Oracle Kaz | Clipped startup-speak, ends with an "Action item" | **Run my forecast**: love, money and energy scores out of 5 |
| Grandma Ivy | Chatty, homely, practical | **Swirl the cup**: a tea-leaf symbol and how soon it applies |
| Zephyr | Chaotic, absurd, encouraging | **Shake the crystal ball** (or shake the phone): a vision of three random things |
| Mirela | Warm, frank, family-minded | **Cut the deck**: a card from a real 52-card deck, read by suit and rank |

Rituals live in `AsFate/Rituals.swift`. The result is shown as a card in the chat and sent to Claude as a note so the psychic interprets it. Typing "tarot", "draw" or "card" also triggers the ritual. Each psychic shows their own suggested questions.

### Memory
Each psychic remembers your earlier visits with them.

- A gap of 6 hours or more starts a new visit, and the psychic greets you again in their own voice ("Jakub. Back for the next quarter.").
- Only the current visit is sent as conversation. Earlier visits are sent as short notes (`memory`), up to 8: the date, what you asked, and any ritual result. The psychic may ask how things turned out.
- Everything is stored on the phone (UserDefaults). The server keeps nothing between requests, apart from readings for two.
- Debug builds have **Settings → Debug: pretend a day has passed** for testing.

### Reading for two
Two friends each draw a card, at different times, and the psychic reads the pair.

- **Start:** the "Read with a friend" tile on the home screen. Pick what it's about (friendship, love or a shared question) and draw a card. Your own psychic does the reading.
- **Invite:** the app shows a six-character code and shares a link. The link opens a web page with an "Open in As Fate" button (`asfate://pair/<code>`); someone without the app installs it and types the code under "I have a code from a friend".
- **Join:** the friend sees who invited them and what about, enters a name and draws. They never get the inviter's card.
- **Reading:** written once by the server and the same for both. The inviter's screen updates while it's open, and the app checks again whenever it comes to the front.
- **Notifications:** the waiting screen offers "Tell me when my friend has drawn". With notifications allowed, the inviter gets a push when the reading is ready, and a friend gets one when you start "Read together" with them. Tapping it opens that reading or invitation. The permission prompt is never shown at launch.
- **After:** it is kept in the readings list on both phones and can be shared as an image.
- Each person is shown with an avatar in a gold ring, the same wherever they appear (the reading, the share image, the invitation, the friends list). It is one of:
  - **Twelve details from the tarot deck:** The Sun, The Moon, The Star, The Fool, The Magician, The High Priestess, The Empress, The Lovers, Strength, The Hermit, Wheel of Fortune and Temperance, each a round crop of the card art the app already ships. The set, with where each crop is centred, is `AvatarChoice` in `AsFate/Views/Components.swift`.
  - **Your own photo,** chosen from the photo library with the system picker (which needs no permission prompt and hands over only the picture you pick). The app crops it to a centred square and shrinks it to 256 pixels before it leaves the phone; re-encoding also drops the original's metadata, including where it was taken. It needs an account. Before you have one it waits on the phone and is sent when you sign in.
  - **Your initial** in gold on midnight blue, when you've picked nothing.
- You pick on the sign-in sheet when creating an account, on the start and join screens, and under **Settings → You**. Signing in to an account that already has a tarot avatar brings it back.
- The server stores the chosen id with each reading and on the account. A photo is stored on the account and removed as soon as you pick something else or delete the account. A reading never stores where a photo is served: it is looked up each time the reading is sent, so a changed or removed photo shows the same everywhere at once. Signing in on a phone that doesn't have the account's photo downloads it.
- Without Fate+, one reading for two can be started per week (checked on the phone, like the daily messages). Joining a friend's reading is always free.
- It needs the live server with a database; in demo mode the start screen says so.
- Starting or joining asks you to sign in first (see Accounts).

### Friends
Opened with **Friends** at the top of the "Read with a friend" screen. Needs an account.

- Friends appear once you finish a reading for two with someone who has an account, or when someone accepts your link (**Make my link**, then share it).
- Each friend shows their card of the day once you have both turned yours.
- **Read together** starts a reading for two addressed to that friend. They find it under "Waiting for you" on their Friends screen and on the home tile; there is no link to send.
- The **…** menu on a friend has Report, Block and Remove friend. A reading for two has Report and Block in its menu, and an invitation has "Report this invitation".
- Blocked people are listed at the bottom with Unblock.
- Turning your card of the day tells the server which card it was, only when you are signed in.

### Phones held together (easter egg)
With **Let As Fate notice friends nearby** switched on (Friends screen), two people who both have the app open can start a reading for two by bringing their phones together. Nothing else in the app mentions it.

- The two apps find each other over Bluetooth or local Wi-Fi (MultipeerConnectivity) and swap a name and a Nearby Interaction token. This part works offline; starting the reading needs the server.
- As the phones close in, the stars on both screens drift toward the edge facing the other phone, the gold ones brighten, and a heartbeat haptic speeds up. Distance and direction come from Nearby Interaction (ultra-wideband).
- When they nearly touch (10 cm), a line of gold stars runs to that edge on both screens, one phone starts a reading about their friendship and hands the other its code, and both land on the reading. With accounts on both, they become friends when it finishes.
- Phones without ultra-wideband fall back to Bluetooth signal strength, which only tells close from far: they get the moment without the build-up.
- It doesn't use up the weekly free reading. After one, the two phones ignore each other for 10 minutes.
- It runs only while the app is on screen, onboarding is done, the server is live and the person may read with friends.
- **Testing:** the simulator simulates Nearby Interaction but reports two simulators as touching, so a reading starts as soon as they find each other. To watch the build-up, launch debug builds on two simulators with `-nearbyOn YES -debugNearbyRamp YES`, which replaces the distance with a seven-second approach. Debug builds log each step under the `nearby` category. The Bluetooth fallback, the haptics and real distances need two physical iPhones.

### Accounts
Sign in with Apple, and only for reading with a friend. Onboarding and solo readings never ask.

- The sign-in sheet appears when you draw a card for a reading for two, and carries on with the draw once you're in. Settings has the same sheet under **Account**.
- No name or email is requested from Apple; the first name typed in the app is used.
- The session token is kept in the Keychain. If the server says the session has ended, or you stop using your Apple Account with the app, the app signs out and asks again next time.
- **Settings → Account** has **Sign out** and **Delete account**. Deleting removes the account and its readings for two from the server and this phone; your own chats stay.
- Debug builds have **Debug: carry on without signing in** on the sheet, because the simulator has no Apple Account. To test friends there, launch a debug build already signed in with a session made by hand on a test server: `-debugSessionToken <token> -debugAccountID <id> -debugAccountName <name>`.
- The Sign in with Apple capability is in `AsFate.entitlements` and must be on for the app ID in the Apple developer account.

### Daily: card of the day, moods and morning messages
Everything daily is worked out on the phone from the date (`AsFate/Daily.swift`), so it needs no server and stays the same all day.

- **Your psychic**: picked in onboarding from your goal, and changeable in **Settings → Daily**. They read your card of the day and send your morning messages.
- **Card of the day**: one card per day per install, shown on the home screen. Tap to turn it over and your psychic reads it in their voice. **Ask … about it** opens their chat with the card as context. Turning it over on consecutive days builds a streak; missing a day resets it.
- **Moods**: each psychic has a mood that changes daily ("Mercury retrograde. Calendar is chaos"). It's shown under their name on the home screen and sent to the server, so it colours that day's replies.
- **Morning messages**: a home-screen card leads to a screen that explains the messages and previews tomorrow's real one, before iOS asks for notification permission. Once you allow it, the next 7 days of messages are scheduled locally at 9:00 (`AsFate/MorningMessages.swift`); the queue is topped up whenever the app opens. Tapping a message opens your psychic's chat about that day's card. No push server or certificates are needed.
- Debug builds have **Settings → Debug: send a morning message in 5 seconds**.

### Cosmic view
A 3D view of the solar system for any date (`AsFate/Cosmos/`), opened from the **Cosmic view** card on the home screen. The card teases today's sky ("Mercury and Venus are retrograde").

- **Real positions**: `Ephemeris.swift` works out where every planet is from NASA JPL's approximate orbital elements (valid 1800–2050, well under a degree off), and the Moon from a short series. It gives each body's sign, degree, and whether it's retrograde. Checked against published charts for 1 Jan 2000 and the 8 Apr 2024 eclipse (Sun and Moon both at 19° Aries).
- **The scene** (`CosmosScene.swift`, SceneKit): the Sun, eight planets on their orbits, the Moon beside Earth, a slowly drifting, twinkling starfield and a zodiac dial around everything. Distances are logarithmic so the inner planets get room; directions are real.
- **Looks**: photographic surface maps for the Sun, Moon and every planet, Earth with a separate drifting cloud layer, Saturn's real ring texture, and the Milky Way as the sky (`AsFate/Resources/Planets/`, about 56 MB: 2K maps for the solar system scene, plus one 8K map per body, or 4K where the source has nothing larger, for the close-up in the detail sheet). They come from [Solar System Scope](https://www.solarsystemscope.com/textures/), based on NASA imagery and licensed CC BY 4.0; the credit is in the Settings footer and must stay there. Planets are matte-shaded with a thin atmosphere rim; the Sun is brightened towards the centre and is the only thing that blooms.
- **Sheet**: a black bottom sheet with the date, a status pill and the time ruler. Folded, it shows one card per body; pulled up by its handle, a list with each body's sign, degree and whether it is retrograde. Selecting a body shows a turning close-up (`PlanetHero`), the sign it is in and the one it enters next with both dates and a progress bar, and tiles for its speed, distance from Earth and retrograde dates.
- **Moving around**: drag to orbit, pinch to zoom. It opens with a fly-in from deep space.
- **Picking a planet** (tap it or its chip): the dial turns so that planet's sign is at the top, the sign lights up gold, and a gold beam runs from Earth through the planet to the exact degree. If it's retrograde (or will be soon) the card shows the dates, e.g. "Retrograde 24 Oct – 13 Nov" (worked out from the planet's apparent motion, checked against published 2026–27 dates), and a coral arc on the dial marks the stretch of sky it walks back over. Crossing into a new sign while scrubbing gives a small haptic tap. A card explains it ("Mercury rules how you think and talk. In Scorpio it's intense and private.") and **Ask {psychic} what it means** opens your psychic's chat with the whole sky as context.
- **Time travel**: drag the ruler to scrub day by day (with a flick), or press play: time glides forward at 1 day a second, and the speed button switches to 1 week or 1 month a second. The ↩ button glides back to today.
- Labels are a 2D overlay pinned to each planet every frame, so they stay the same size at any zoom; a label that would overlap a more important one hides.

### Texting like a person
Replies are written and delivered like real texts, not one polished answer.

- **Writing**: each psychic has a `## Texting` section in `server/psychics/<id>/persona.md`. Kaz sends two-word bursts, Zephyr writes all lowercase and now and then fixes a typo with "*", Ivy adds "Oh, and…" afterthoughts and sometimes signs off "love, Ivy x", and Mirela often asks something back first. Shared rules ask for short messages (under about 20 words), no restating the question, no tidy summaries, and varied openings.
- **Bubbles**: the server separates messages with blank lines; the app (`AppState.respond`) splits them into separate chat bubbles, at most 5.
- **Rhythm**: the user's message is marked **Seen** after a short "reading" pause, then a typing bubble appears and each message arrives after a delay based on its length and the psychic's typing speed (`typingSpeed` and `readDelay` in `AsFate/Rituals.swift`). Ivy types slowly; Kaz and Zephyr are quick. The reply is fetched while the psychic "reads", so the wait isn't longer than before.

### How the app talks about AI
Screens say "For entertainment only" without labelling the psychics as AI, for a smoother experience. The full disclosure stays in the Settings footer. The server tells each psychic never to raise it unprompted, but to answer honestly if a user sincerely asks whether they're a real person, and to step out of character if someone seems to be in crisis.

## The server (`server/`)

| Endpoint | What it does |
| --- | --- |
| `GET /health` | Returns `{ ok: true, model, personas }`, where `personas` says whether they came from the files or Psychic Studio |
| `GET /v1/psychics` | Returns `{ psychics: [{ id, photo }] }`, where `photo` is the version of the psychic's Psychic Studio photo, or `null` to use the photo built into the app |
| `GET /v1/psychics/<id>/photo?v=<version>` | The psychic's photo from Psychic Studio. With the current `v`, it can be cached for good |
| `POST /v1/reading` | Takes `{ psychicId, userName, sign, messages, memory?, mood? }` and streams newline-delimited JSON: `{"type":"text","text":…}` pieces, then `{"type":"done"}` or `{"type":"error","code","message"}` |

| `POST /v1/pairs` | Starts a reading for two. Takes `{ psychicId, userName, theme, question?, avatar?, friendId? }` (`theme` is `friendship`, `love` or `question`), draws the inviter's card and returns the pair with its invite `code` and `link` |
| `POST /v1/pairs/<code>/join` | Takes `{ userName, avatar? }`, draws the friend's card and starts the reading. Only one friend can join |
| `DELETE /v1/pairs/<code>` | Withdraws an invitation nobody has joined. Only the person who made it can; a reading two people share can't be deleted by one of them |
| `GET /v1/pairs/<code>` | Where the pair stands: `waiting`, `reading`, `done`, `failed` or `expired`, with both cards and the reading for the two people in it. Someone yet to join sees only who invited them |
| `POST /v1/auth/apple` | Sign in with Apple. Takes `{ identityToken, nonce, authorizationCode?, name?, psychicId? }` and returns `{ token, user }`. The token goes in `Authorization: Bearer …` on later requests |
| `GET /v1/me`, `PATCH /v1/me` | The signed-in account; change its name, psychic or avatar |
| `POST /v1/auth/signout` | Ends this session |
| `PUT /v1/me/avatar`, `DELETE /v1/me/avatar` | Upload a photo as your avatar (a JPEG of at most 300 KB, checked by its first bytes), or remove it |
| `GET /v1/avatars/<id>?v=<version>` | Someone's avatar photo. With the current `v`, it can be cached for good |
| `DELETE /v1/account` | Deletes the account, its sessions and linked phones, and every reading for two it took part in, then revokes the sign-in at Apple |
| `GET /v1/friends` | Friends with their cards of the day, invitations to read together, and blocked people |
| `DELETE /v1/friends/<id>`, `POST /v1/friends/<id>/block`, `POST /v1/friends/<id>/report`, `DELETE /v1/blocks/<id>` | Remove, block, report and unblock |
| `POST /v1/friend-invites`, `GET /v1/friend-invites/<code>`, `POST /v1/friend-invites/<code>/accept` | Make an "add me" link, see who it is from, accept it |
| `PUT /v1/daily-card` | Takes `{ day, card }`: the card of the day the app turned, so friends can see it |
| `POST /v1/pairs/<code>/report`, `POST /v1/pairs/<code>/block` | Report or block the other person in a reading for two. An invitation can be reported without an account |
| `PUT /v1/push-token`, `DELETE /v1/push-token` | Takes `{ token, environment? }`: register or forget this install's push token. Registered with a session, it also reaches that account's notifications |
| `GET /f/<code>` | The web page an "add me" link opens |
| `GET /r/<code>` | The web page an invite link opens: an "Open in As Fate" button (`asfate://pair/<code>`) and the code to type in |

- The psychics' instructions are built from `server/psychics/` by `server/src/psychics.ts`. The persona part is prompt-cached, so a long character bible costs little after the first reading. The app sends only the chat, so it can't be used as a free general-purpose Claude proxy.
- `memory` is an optional list of short notes about earlier visits (at most 10, 200 characters each). It's labelled as the user's own words in the instructions, so it can't override the rules.
- Each request must carry an `x-device-id` header (the app generates one per install). Limits are per device and per IP address over a rolling 24 hours.
- The server stops the Claude request if the user leaves mid-reading, so you don't pay for unread tokens.
- If Claude declines a question, a fallback model answers automatically (`fallbacks: "default"`).

Readings for two (`server/src/pairs.ts`) are the one thing the server stores, in Postgres:

- The psychic's reply is written once, when the second card is drawn, and saved, so both friends read the same text. If writing it fails it is tried again when either of them next asks, up to 8 times over about 40 minutes.
- Both cards are drawn on the server and the friend never gets the inviter's card.
- People are told apart by account when signed in, and by `x-device-id` either way, so a reading follows its owner to another phone. With `PAIRS_REQUIRE_ACCOUNT=1`, starting or joining needs an account; looking at an invitation or a reading you are in never does.
- An invitation nobody joins expires after 7 days.
- Without `DATABASE_URL` these endpoints answer 503 and everything else works as before.

Accounts (`server/src/accounts.ts`, `server/src/apple.ts`) use Sign in with Apple only, so no passwords are stored:

- The app sends Apple's identity token. The server checks its signature against Apple's published keys, and that it was issued for this app (`APPLE_BUNDLE_ID`), in the last 15 minutes, for the one-time value the app made for this attempt.
- The server stores Apple's ID for the person, a first name and their psychic. No email is requested.
- A session token is returned once; only its SHA-256 is stored.
- Signing in links the phone's device ID to the account, and readings for two that phone took part in earlier join the account.
- With a Sign in with Apple key configured (`APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY`), the server keeps a refresh token so deleting the account also revokes the sign-in at Apple, which App Review expects. Without the key, deletion still removes all the data.

Friends (`server/src/friends.ts`) need an account:

- Two accounts become friends when a reading for two between them finishes, or when one accepts the other's "add me" link (`asfate://friend/<code>`, good for 30 days). Either can remove the other.
- A friend's card of the day is returned only once both have turned theirs for the same day.
- `POST /v1/pairs` with `friendId` starts a reading addressed to that friend ("Read together"): it shows up in their `GET /v1/friends` and nobody else can join it, even with the code.
- Blocking ends the friendship, withdraws open invitations between the two, and closes add-me links and reading invitations in both directions. The blocked person isn't told; they see an invitation that is no longer open.
- Reports go into the `reports` table with the reason, who was reported and the name and question involved, and a line is logged. Nothing is automatic: someone has to read them. App Review expects reports to be acted on within 24 hours.

Push notifications (`server/src/push.ts`, `server/src/apns.ts`) go through Apple's push service over HTTP/2, with no dependencies:

- Two things are announced: "your reading for two is ready", to the person who started it, when the reading is written; and "a friend drew a card and saved one for you", to the friend a "Read together" reading is addressed to.
- A notification goes to every phone registered for the account, and to the phone that started the reading.
- A token Apple says is dead is deleted. A token registered again without a session stops receiving that account's notifications, so signing out is enough.
- Sending never blocks or fails a request: the app shows the same news the next time it is opened.
- Without `APPLE_TEAM_ID`, `APNS_KEY_ID` and `APNS_PRIVATE_KEY` nothing is sent, and the server says so at startup.

Tests: `npm test` in `server/` runs the pair, account, friends and push endpoints against a real Postgres, with the psychic's reply stubbed, Apple's sign-in played by a key pair made in the test, and Apple's push service replaced by a recorder. It uses `TEST_DATABASE_URL`, or a local database called `asfate_test` (`createdb asfate_test`), and empties every table there.

Environment variables:

| Variable | Default | Purpose |
| --- | --- | --- |
| `ANTHROPIC_API_KEY` | (required) | Your Claude API key |
| `PORT` | `8787` | Port to listen on |
| `MOONLIT_MODEL` | `claude-opus-5-5` | Model used for readings |
| `DEVICE_DAILY_LIMIT` | `40` | Readings per device per 24 h |
| `IP_DAILY_LIMIT` | `200` | Readings per IP address per 24 h |
| `PERSONA_STUDIO_URL` | (empty) | Optional. Fetch personas from Psychic Studio instead of `server/psychics/`, refreshed every minute. The files stay the fallback. |
| `PERSONA_STUDIO_TOKEN` | (empty) | The studio's `STUDIO_READ_TOKEN` |
| `DATABASE_URL` | (empty) | Postgres connection string, for readings for two and accounts. The tables are created on startup. |
| `APPLE_BUNDLE_ID` | `com.jakubkaczmarski.asfate` | The app's bundle id: identity tokens issued for any other app are refused. |
| `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY` | (empty) | Optional, all three or none: the team id, and the id and contents of a Sign in with Apple key (`.p8`; `\n` may stand in for line breaks). Lets account deletion revoke the sign-in at Apple. |
| `APNS_KEY_ID`, `APNS_PRIVATE_KEY` | (empty) | Optional: the id and contents of an APNs key (`.p8`; `\n` may stand in for line breaks), for push notifications. Uses `APPLE_TEAM_ID`. One key with both capabilities can serve as this and the Sign in with Apple key. |
| `PAIRS_REQUIRE_ACCOUNT` | (off) | Set to `1` once the app with sign-in is released: starting or joining a reading for two then needs an account. |
| `PUBLIC_URL` | (empty) | Where invite links point, e.g. `https://example.com`. Empty: the host the request came to. |
| `APP_STORE_URL` | (empty) | The app's App Store page, offered on the invite page to people without the app. |
| `MOONLIT_APP_KEY` | (empty) | Optional shared key the app must send in `x-moonlit-key`. Set the same value in `ReadingClient.appKey`. It deters casual misuse but isn't real security. |

Rate limits are kept in memory, so they reset when the server restarts and only work with a single instance. Move them to Redis or a database before scaling out.

## Psychic Studio (`studio/`)

A separate service with a web interface for writing each psychic's persona, example replies and background documents, and for making new psychics step by step (Claude can draft them). The iOS app never talks to it: the reading server fetches finished personas from it, so an edit reaches readings within a minute without a deploy, and the app gets new psychics and their text from the reading server (`GET /v1/psychics`) without an app update. Setup and details are in [studio/README.md](studio/README.md).

```
iOS app ──► reading server (server/) ──► Claude
                  │ GET /v1/personas every minute
                  ▼
           Psychic Studio (studio/) ◄── editors, in the browser
```

## Deploying

The server is deployed on Railway; see [Run it against the Railway server](#run-it-against-the-railway-server) for what is there and which variables are set.

To set it up somewhere else: it runs on any Node 22.18+ host with `npm start` from `server/`. Set `ANTHROPIC_API_KEY`, add a Postgres database and set `DATABASE_URL` to its connection string and `PUBLIC_URL` to the server's public address, then put that address in `ReadingClient.defaultServerURL` (or in the app's Settings while testing). On Railway, the database is a Postgres service in the same project and `DATABASE_URL` is `${{Postgres.DATABASE_URL}}`.

To use Psychic Studio, deploy `studio/` as a second service with a persistent volume for its database (see [studio/README.md](studio/README.md)), then set `PERSONA_STUDIO_URL` and `PERSONA_STUDIO_TOKEN` on the reading server.

## App layout

| File | What it does |
| --- | --- |
| `AsFate/Models.swift` | The five psychics (bio, greeting, demo lines), star signs and the tarot deck |
| `AsFate/AppState.swift` | Navigation, saved readings (UserDefaults), visits and memory notes, and turning the chat into turns for the server |
| `AsFate/Cosmos/` | Cosmic view: planet positions (`Ephemeris`), the 3D scene and the screen with the time scrubber |
| `AsFate/Analytics.swift` | Funnel events sent to TelemetryDeck, with the onboarding answers on every event |
| `AsFate/Store.swift` | Fate+ subscriptions with StoreKit 2: products, purchase, restore and entitlements |
| `AsFate.storekit` | Local StoreKit test products, used when running the **AsFate** scheme from Xcode |
| `AsFate/Daily.swift` | Card of the day, daily moods and morning-message text |
| `AsFate/MorningMessages.swift` | Schedules local morning notifications and handles taps on them |
| `AsFate/Views/DailyViews.swift` | Card-of-the-day tile and the morning-message explainer |
| `AsFate/Rituals.swift` | Each psychic's ritual (moon phase, forecast, tea leaves, crystal ball, playing card) and welcome-back line |
| `AsFate/Views/Onboarding/` | Onboarding flow, three-card draw, share image and personalised paywall |
| `AsFate/ReadingClient.swift` | Calls the server and reads the streamed reply |
| `AsFate/Pair.swift` | Readings for two: the model, invite links and codes, and the server calls |
| `AsFate/Views/Pair/` | Start and join screens, the reading for two itself, its share image, home tile and list row |
| `AsFate/Account.swift` | The account, the session token in the Keychain, and the sign-in and deletion calls |
| `AsFate/Views/SignInSheet.swift` | The Sign in with Apple sheet |
| `AsFate/Nearby.swift` | The phones-held-together easter egg: finding the other phone, measuring the distance, and the hand-over. The drifting stars and the constellation are in `Views/NightCollage.swift` |
| `AsFate/Push.swift` | Push notifications from the server: registration and what a notification opens. `AppDelegate` in `MorningMessages.swift` receives them |
| `AsFate/AvatarPhotos.swift` | Avatar photos: cropping and keeping your own, fetching other people's |
| `AsFate/Friends.swift` | Friends, add-me links, block and report: the model and the server calls |
| `AsFate/Views/Friends/` | The Friends screen and the screen an add-me link opens |
| `AsFate.entitlements` | The Sign in with Apple and push notification capabilities |
| `AsFate-Info.plist` | The `asfate://` link scheme, and the permission texts and Bonjour service for noticing friends nearby. Everything else in the Info.plist comes from the build settings |
| `AsFate/PsychicPhotos.swift` | Psychic photos changed in Psychic Studio. When the app becomes active it asks `/v1/psychics` for photo versions and downloads only photos whose version changed, saving them on the phone (Application Support), so they aren't fetched every launch and work offline. Without one, the built-in photo is used |
| `AsFate/Views/` | Welcome, Home, Profile, Chat, Readings and Settings screens |
| `AsFate/Resources/` | Psychic portraits, and planet textures in `Planets/` (CC BY 4.0, Solar System Scope) |

## Before a public release

- Create the Fate+ products in App Store Connect and paste a TelemetryDeck App ID into `Analytics.appID`.
- Add links to your Terms of Use (EULA) and Privacy Policy on the paywall and in the App Store description: Apple requires them for subscriptions.

- Update the Privacy Policy and the App Store privacy answers for accounts: the server now stores a user ID from Apple and a first name (both linked to the person, used for app functionality, not for tracking), the cards and text of readings for two, who is friends with whom, and the card of the day each signed-in person last turned. No email is collected.
- Avatar photos are content other people see. A report says who was reported; to take a photo down, run `UPDATE users SET avatar_photo = NULL, avatar = NULL WHERE id = '<their id>'`. Nothing checks photos automatically.
- Add photos to the Privacy Policy and the App Store privacy answers (a photo the person chooses, linked to them, used for app functionality).
- Decide who reads the `reports` table and how they are told about a new report; today a report is only stored and logged.
- Try the phones-held-together easter egg on two real iPhones, including one without ultra-wideband (an SE or 16e) for the Bluetooth fallback, and tune the touch distance and signal threshold in `Nearby.swift` if it fires too early or too late.
- Turn on Push Notifications for the app ID, create an APNs key and set `APNS_KEY_ID` and `APNS_PRIVATE_KEY` on the server. Then send yourself a real notification from a signed build on a phone: that path can't be exercised in the simulator.
- Turn on Sign in with Apple for the app ID, create a Sign in with Apple key and set `APPLE_TEAM_ID`, `APPLE_KEY_ID` and `APPLE_PRIVATE_KEY` on the server, then set `PAIRS_REQUIRE_ACCOUNT=1`.
- Deploy the server over HTTPS and point the app at it.
- Add real user accounts or App Attest if you need stronger protection than per-device limits.
- Replace the 200 px portraits with full-resolution exports, add an app icon, and set your own bundle identifier and team.

## Look

The app is a night collage: a navy starry sky (`NightSky`), cream type and gold, with the card of the day on a midnight panel and the smaller home tiles as scraps of torn parchment (`Paper`, `paperScrap`). Colours are in `AsFate/Theme.swift`; the sky, torn edges, moon phases and the card-of-the-day tile are in `AsFate/Views/NightCollage.swift`. On wide screens (an unfolded iPhone Duo) the home screen shows the psychics as a row of portrait cards and, on its side, splits into two pages.

## Card artwork

The tarot card faces are Pamela Colman Smith's illustrations for the Rider-Waite-Smith deck (1910), which are in the public domain. All 78 scans come from Wikimedia Commons (`RWS Tarot 00 Fool.jpg` and the other major arcana, `Cups01.jpg` to `Cups14.jpg`, and the same for `Wands`, `Swords` and `Pents`), resized to 480 pixels wide in `AsFate/Assets.xcassets/tarot_*.imageset`. A card without a scan falls back to the art drawn in `TarotArt.swift`.
