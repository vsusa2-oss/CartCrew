# CartCrew

**One shopping list for the whole family, on Android, iPhone and the web.**

Everyone in the home sees the same list, live. Say "butter chicken" and CartCrew suggests the ingredients and which store to try. When someone buys the milk, everyone knows, so nobody buys it twice.

[Install](#install) · [Your information](#your-information-read-this-before-you-install) · [How it works](#how-it-works) · [Security](#security) · [Run your own copy](#run-your-own-copy)

## What it does

- **Shared lists by store**, with what is already at home.
- **Add by voice or typing.** Name a dish to get its ingredients, or an item to get likely stores nearby. CartCrew asks when it isn't sure what you meant.
- **Works offline** and catches up when the connection returns.
- **Your choice of assistant.** Connect Gemini, Claude or ChatGPT and talk to your list from there. ChatGPT can change lists only on its business and education plans. Siri isn't available yet.
- **Invite the family** with a link or a home code. Sign in with a phone number, Google or an email link.

Made for homes in the US, UK and India.

## Install

CartCrew is a test version for now. Please read [Your information](#your-information-read-this-before-you-install) first.

| Phone | How |
|---|---|
| **Android** | On the [Releases page](https://github.com/vsusa2-oss/CartCrew/releases/latest), download `CartCrew.apk`, open it, and allow your browser to install apps when Android asks |
| **iPhone** | Open [cartcrew-sandbox.web.app](https://cartcrew-sandbox.web.app) in Safari, tap Share, then **Add to Home Screen** |
| **Computer** | Open [cartcrew-sandbox.web.app](https://cartcrew-sandbox.web.app) |

## Your information: read this before you install

**What CartCrew keeps:** your name, phone number or email, your home's postal code, your lists, and photos you add. A full address is optional.

**Who can see it**
- Members of your home see your name, your lists, and only the last four digits of your phone number.
- Other homes see nothing.
- Anyone who has a photo's link can open that photo.
- An assistant sees your home's lists only after you approve it. It never gets your full address.
- The person who runs CartCrew's Google project can open the stored data. It is encrypted on disk and in transit, but not end to end.

**What leaves CartCrew**
- What you say or type to look up items goes to Gemini on Google Cloud, without your name, phone number or address.
- Store searches send only a postal code, or a location rounded to about 1 km.
- Your phone or browser turns speech into text. CartCrew receives only the text.

**What the app asks for:** microphone, location and notifications. You can say no to any of them and still use your lists.

**Leaving:** delete your account in the app whenever you like. Your profile and photos are removed, and your name on shared lists becomes "Deleted Member". Backup copies are gone within seven days.

There is no formal privacy policy yet, and no outside company has tested the security. Both are needed before a public launch. **[Full security and privacy page](docs/SECURITY.md)**

## How it works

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
    osm["OpenStreetMap<br/>stores near a postal code"]
    twilio["Twilio<br/>invite texts, off until set up"]
    places["Google Places<br/>off until set up"]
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
  calls -.-> places
  secrets --> calls
```

| Part | What it does |
|---|---|
| Android and web apps | One Flutter app for lists, stock, voice and invites |
| Firebase Authentication | Sign-in by text message code, Google or email link |
| Cloud Firestore | The database. Sends each change to everyone in the home |
| Security rules | Check every read and write from a phone |
| Cloud Functions | Homes, invites, store search, dish lookup, notifications |
| Assistant gateway | Lets an approved assistant use the list |
| Secret Manager | Holds keys, so none are in this code |

### What happens when you add an item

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

**[All diagrams](docs/ARCHITECTURE.md):** sign-in and joining, connecting an assistant, two people buying the same thing, notifications, stored data, and publishing.

## Security

```mermaid
flowchart LR
  subgraph untrusted["Not trusted"]
    phone["Phones and browsers"]
    bot["Assistants"]
    net["Internet"]
  end
  subgraph gate["Every request is checked here"]
    id["Who are you?<br/>Firebase ID token or OAuth token"]
    member["Are you in this home?<br/>Checked on every request"]
    rule["Are you allowed to do this?<br/>Role, scope, valid data, limits"]
  end
  subgraph trusted["Closed to the outside"]
    store[("Firestore and Storage<br/>encrypted on disk")]
    sec["Secret Manager"]
  end
  phone --> net
  bot --> net
  net -- "HTTPS only" --> id --> member --> rule --> store
  sec --> rule
```

- **Every request is checked** for who you are, whether you belong to the home, and whether you may do that.
- **No passwords.** You sign in with a one-time code, Google or an email link, and wrong codes are limited.
- **Removing someone works at once**, and the home code changes so they can't come back with the old one.
- **Assistants get limited access** that lasts an hour at a time and ends when you tap Disconnect.
- **No keys are in this code**, and only this repository's `main` branch can publish.
- **The database is backed up daily** and locked against accidental deletion.

**[Protection for each component, and what isn't done yet](docs/SECURITY.md)**

## Run your own copy

1. Create a project in the [Firebase console](https://console.firebase.google.com) with an ID starting with `cartcrew`, and choose the Blaze plan.
2. In a fork, change `REPO` and `REPO_ID` in `setup.sh` to your repository.
3. In [Cloud Shell](https://shell.cloud.google.com/?show=terminal), run `bash <(curl -fsSL https://raw.githubusercontent.com/vsusa2-oss/CartCrew/main/setup.sh)`.
4. Put the project ID and number it prints in `deploy.env` as `PROJECT=` and `PROJECT_NUMBER=`, and push to `main`. GitHub Actions tests, deploys, and adds an installable `CartCrew.apk` under Releases.
5. For Google sign-in, turn on Google under Authentication in the console.

No key or password is stored anywhere in this repository. Invitation texts through Twilio and Google Places search stay off until their secrets are set in Secret Manager.

### Work on the code

```
cd functions && npm ci && npm run build && npm test   # needs Java 21
cd app && flutter test
cd app && flutter run -d chrome -t lib/main_demo.dart
```

### What is where

- `app/` Flutter app. `lib/main.dart` is the real app and `lib/main_demo.dart` runs without a server.
- `functions/` Cloud Functions, and the tools that the assistants share.
- `hosting/` Plain web pages, including the one where someone approves an assistant.
- `firestore.rules`, `storage.rules` Who may read and change what.
