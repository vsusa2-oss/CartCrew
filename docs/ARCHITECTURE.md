# CartCrew architecture

How CartCrew is put together, what each part does, and how information moves between the parts. The protection around each part is in [SECURITY.md](SECURITY.md).

GitHub draws the diagrams on this page by itself. On a phone, tap a diagram's expand button to zoom.

## 1. The whole system

[![CartCrew architecture: the family uses the Android app, the web app or an assistant. Every request passes sign-in, security rules, server functions or the assistant gateway before it reaches the encrypted stored data. Background functions then notify the family.](architecture.png)](architecture.png)

### Technical architecture

[![CartCrew technical architecture: client apps, Firebase Hosting, Authentication, Firestore, Storage, Cloud Functions, background work, outside APIs and the publishing pipeline, with a table of all 15 connections.](technical-architecture.png)](technical-architecture.png)

### The same system as a flow chart

```mermaid
flowchart TB
  subgraph people["People and their devices"]
    android["Android app<br/>Flutter, signed APK"]
    web["Web app<br/>iPhone and any browser"]
    bots["Gemini, Claude, ChatGPT<br/>each person connects their own"]
  end

  subgraph firebase["CartCrew project on Google Cloud"]
    hosting["Firebase Hosting<br/>web app, approval page, HTTPS"]
    auth["Firebase Authentication<br/>phone code, Google, email link"]
    rules{{"Security rules<br/>checked on every read and write"}}
    db[("Cloud Firestore<br/>homes, lists, stock, activity")]
    files[("Cloud Storage<br/>photos")]
    calls["Callable functions<br/>homes, invites, stores, planItems"]
    gateway["Assistant gateway<br/>sign-in, MCP and REST"]
    triggers["Background functions<br/>activity, counts, notifications, clean-up"]
    secrets["Secret Manager<br/>phone salt, signing key, optional keys"]
    ai["Gemini on Google Cloud<br/>dish to ingredients"]
    push["Cloud Messaging"]
  end

  subgraph outside["Outside services"]
    osm["OpenStreetMap<br/>postal codes, and stores if Google Maps fails"]
    twilio["Twilio<br/>invite texts, off until set up"]
    places["Google Maps<br/>stores near a postal code"]
  end

  android --> auth
  web --> auth
  web --> hosting
  android --> rules
  web --> rules
  rules --> db
  android --> files
  web --> files
  android --> calls
  web --> calls
  bots --> hosting
  hosting --> gateway
  gateway --> db
  calls --> db
  db --> triggers
  triggers --> db
  triggers --> push
  push --> android
  calls --> ai
  calls --> osm
  gateway --> osm
  calls -.-> twilio
  calls --> places
  secrets --> calls
```

Boxes marked "off until set up" are built but not in use.

## 2. Components

| Component | What it does | Where it lives | Needed? |
|---|---|---|---|
| Android app | Lists, stock, mic, invites, notifications. Works offline | `app/`, released as `CartCrew.apk` | Yes |
| Web app | The same app in a browser, for iPhone and computers. No notifications | `app/`, served by Hosting | Yes |
| Firebase Hosting | Serves the web app and plain pages, and passes assistant traffic to the gateway | `firebase.json`, `hosting/` | Yes |
| Firebase Authentication | Proves who someone is: phone code, Google or email link | `app/lib/data/firebase_services.dart` | Yes |
| Cloud Firestore | The database. Sends changes to every phone in the home | `firestore.rules`, `firestore.indexes.json` | Yes |
| Cloud Storage | Item, home and profile photos | `storage.rules` | For photos |
| Callable functions | Anything a phone must not do alone: create homes, invite, join, change roles, delete accounts | `functions/src/households.ts` | Yes |
| `planItems` | Turns a dish or spoken sentence into items, likely stores and a question when unclear | `functions/src/plan.ts` | For dishes and checks |
| `searchProducts` | For a search such as "banana" or "medicine", asks Gemini which nearby shops usually sell it, in which units and sizes. It knows what a kind of shop sells, not what is on a shop's shelves, and the app says so. Saves nothing | `functions/src/search.ts` | For product search |
| `findPictures` | Makes a generic picture of each product with Gemini, such as a bowl of rice, and keeps it for everyone. **Paused since 2 January 2027** because each new one costs money: `making` in the file switches it back on, at most 100 a day. Pictures already made still show. When the image model is too busy, `drawWaiting` finishes the rest every five minutes | `functions/src/pictures.ts` | For pictures |
| `findAisles` | Asks Gemini where each item stands in a shop, such as with the vegetables or with the milk and eggs, and keeps the answer for everyone, with an emoji that stands in until there is a picture. The app shows each shop's list in those groups and remembers them, so they work with no signal | `functions/src/aisles.ts` | For grouping |
| `getNearbyStores` | Finds stores near a postal code or a rounded location. After a home changes its address, it measures the home's stores again and marks those left behind, over 50 km away or in another country, so nothing offers them | `functions/src/stores.ts` | For store search |
| `onStoreCreated`, `tidyHomes`, `separateStores` | Keep one entry per shop: the same name, and within 500 m when both places are known. What moved is remembered, so an admin can separate them again | `functions/src/tidy.ts` | Yes |
| Assistant gateway | Lets Gemini, Claude and ChatGPT use the list after someone approves them | `functions/src/assistant/` | For assistants |
| Background functions | Activity feed, item counts, batched notifications, expired invites | `functions/src/activity.ts`, `households.ts` | Yes |
| Secret Manager | Keeps the phone salt, the Android signing key and optional service keys | made by `scripts/` | Yes |
| GitHub Actions | Tests, publishes and builds the APK on every change to `main` | `.github/workflows/` | Yes |

## 3. How the parts connect

| From | To | Over | Proof of identity |
|---|---|---|---|
| App | Authentication | HTTPS | Text message code, Google or email link |
| App | Firestore | HTTPS, encrypted stream | Firebase ID token, then security rules |
| App | Storage | HTTPS | Firebase ID token, then storage rules |
| App | Callable functions | HTTPS | Firebase ID token, then checks in the function |
| Assistant | Gateway (`/mcp`, `/v1`) | HTTPS | OAuth access token, one hour, for the home the person has open |
| Functions | Firestore, Storage, Messaging, Gemini, Google Maps | Google's network | The functions' own service account, no key file |
| Functions | OpenStreetMap | HTTPS | None. Only an area is sent |
| GitHub Actions | Google Cloud | HTTPS | Short-lived proof from GitHub, no stored key |

## 4. Data flows

### Adding an item by voice or text

```mermaid
sequenceDiagram
  actor P as Person
  participant A as App
  participant F as planItems
  participant G as Gemini on Google Cloud
  participant D as Firestore
  participant H as Family phones
  P->>A: "Butter chicken, and paneer at Costco"
  Note over A: The phone or browser turns speech into text
  A->>F: Text and ID token
  F->>D: Read the home's stores
  F->>G: Text, country, store names and distances
  G-->>F: Items, likely stores, a question if unclear
  F-->>A: Checked and trimmed answer
  A->>P: Shows the list, or asks the question
  P->>A: Unticks what they have and taps Add
  A->>D: Writes the items (security rules check each one)
  D-->>H: The new items appear
```

Offline, the app skips the lookup, works out simple items itself, and sends them when the connection is back.

### Signing in and joining a home

```mermaid
sequenceDiagram
  actor N as New member
  participant A as App
  participant Au as Authentication
  participant F as acceptInvite
  participant D as Firestore
  N->>A: Opens an invite link or types a code
  A->>Au: Phone number
  Au->>Au: limitOtpSms checks the limits
  Au-->>N: Text message with a code
  N->>A: Types the code
  A->>Au: Code
  Au-->>A: ID token with the verified phone
  A->>F: Invite token or home code
  F->>D: One transaction: invite open, right phone, room in the home
  D-->>F: Done
  F-->>A: Joined as Member or Admin
```

### Connecting Gemini, Claude or ChatGPT

```mermaid
sequenceDiagram
  actor P as Person
  participant B as Assistant
  participant W as Approval page
  participant G as Gateway
  participant D as Firestore
  P->>B: Connect CartCrew
  B->>G: Register, then ask for approval with a PKCE challenge
  G-->>W: Page shows who is asking and what they can do
  P->>W: Signs in and taps Allow
  W->>G: Approval and ID token
  G->>D: Saves the connection and a hashed, one-use code
  G-->>B: Code
  B->>G: Code and PKCE secret
  G-->>B: Access token (1 hour) and refresh token
  P->>B: "Add milk"
  B->>G: add_items with the access token
  G->>D: Checks token, connection, membership and limits, then adds
  G-->>B: "Added Milk"
```

### Showing a picture of an item

Making new pictures is paused, so today the app stops at the first step: it shows the picture if there is one, and otherwise an emoji.

```mermaid
sequenceDiagram
  participant A as App
  participant D as Firestore
  participant F as findPictures
  participant G as Gemini on Google Cloud
  A->>D: Picture for "biryani"?
  alt Someone needed it before
    D-->>A: Picture, kept on the phone for offline use
  else First time
    A->>F: Item names
    F->>G: What are these, and what do they look like?
    G-->>F: A short description of each
    F->>G: Draw it
    G-->>F: Picture
    F->>D: Saves a small copy
    A->>D: Reads the picture
  end
```

### Two people buy the same thing

```mermaid
sequenceDiagram
  participant A as Phone A
  participant R as Security rules
  participant D as Firestore
  participant B as Phone B
  A->>R: Bought milk
  R->>D: Allowed, A gets the credit
  B->>R: Bought milk a moment later, or after being offline
  R--xB: Refused, already bought
  B->>R: Also tapped by B
  R->>D: Allowed, recorded next to A's credit
```

### Notifications

```mermaid
flowchart LR
  item["Item changes"] --> log["onItemWritten<br/>writes the activity feed"]
  log --> wait["Waits 60 seconds<br/>and groups changes"]
  wait --> quiet{"Quiet hours?"}
  quiet -- "No" --> send["Cloud Messaging"] --> phone["Android phones of<br/>the other members"]
  quiet -- "Yes" --> skip["Not sent<br/>still in the feed"]
```

## 5. What is stored

```mermaid
erDiagram
  USERS ||--o| HOUSEHOLDS : "belongs to"
  USERS ||--o{ CONNECTED_APPS : "approved"
  HOUSEHOLDS ||--|{ MEMBERS : has
  HOUSEHOLDS ||--|{ STORES : has
  HOUSEHOLDS ||--o{ ITEMS : has
  HOUSEHOLDS ||--o{ HOME_STOCK : has
  HOUSEHOLDS ||--o{ INVITATIONS : has
  HOUSEHOLDS ||--o{ ACTIVITY_LOGS : has
  USERS {
    string displayName
    string phoneE164 "only its owner can read it"
    string householdId "the home that is open"
    array homeIds "every home, set by the server"
    array fcmTokens "notification addresses"
  }
  HOUSEHOLDS {
    string name
    string country
    string postalCode
    string address "optional"
    string backupCode "home code"
  }
  MEMBERS {
    string role "ADMIN or MEMBER"
    string phoneMasked "last four digits"
  }
  ITEMS {
    string name
    string status
    string storeId
    string addedBy
    string boughtBy
  }
  INVITATIONS {
    string phoneHash
    string tokenHash
    string phoneMasked
    date expiresAt
  }
  CONNECTED_APPS {
    string clientName
    array scopes
    string status
  }
```

`pictures` holds the generic product photos. Any signed-in phone can open one, and only the server can add one.

`aisles` holds the group of each thing, under a hash without its name. Only the server can read or write it.

### One entry for each thing

- **Shops.** Two entries with the same name within 500 metres become one (`functions/src/tidy.ts`). An admin can take them apart again.
- **Items.** When several people ask for the same thing at the same shop, by app, voice or assistant, `onItemWritten` keeps one item with every name (`askedBy`) and every different amount ("2 gallons + 1 gallon"). The app shows it that way at once, also offline. A different size or brand stays separate. Only items still to buy count, so a bought item can always be added again. The others stay for 30 days as `COMBINED`, on no list, so a tick from a phone that was offline still counts.
- **Asking first.** An item that is on another shop's list, or in stock at home, is pointed out before it is added, and can still be added.

The server also keeps collections that no phone can open: `storeMerges` inside each home, and `oauthTokens`, `oauthClients`, `joinCodes`, `rateLimits`, `idempotency`, `storeCache` and `notifyBatches`.

## 6. From code to phones

```mermaid
flowchart LR
  push["Change on main"] --> test["Tests<br/>server, rules and app"]
  test --> deploy["Publish to Google Cloud<br/>short-lived sign-in, no keys"]
  deploy --> live["Live checks"]
  deploy --> apk["Build and sign the APK<br/>key from Secret Manager"]
  apk --> phone["Start it on an<br/>emulated phone"]
  phone --> release["GitHub Release<br/>CartCrew.apk"]
```

Only the `main` branch of this one repository can publish. `setup.sh` creates that permission once.
