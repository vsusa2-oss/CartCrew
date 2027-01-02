# CartCrew security and privacy

What CartCrew protects, how, and what is not done yet. The parts and flows are drawn in [ARCHITECTURE.md](ARCHITECTURE.md).

**To report a problem,** open the repository's Security tab and choose "Report a vulnerability" if it is offered. Otherwise open an issue that says only that you found a security problem, without the details.

## 1. Trust boundaries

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

The app itself is never trusted. Someone who changes the app, or skips it, meets the same checks.

## 2. Personal information

| Information | Who can read it | How it is stored | Kept until |
|---|---|---|---|
| Full phone number | Only its owner, and the server | Profile and Authentication, encrypted on disk | Account deleted |
| Phone number, others in the home | Members see the last four digits | Masked before saving | Member leaves |
| Phone number on an invite | Nobody | Keyed hash (HMAC-SHA-256 with a secret salt), plus last four digits | Home deleted |
| Email address | Only its owner, and the server | Authentication | Account deleted |
| Name and profile photo link | Members of the same home | Firestore | Replaced by "Deleted Member" when the account is deleted |
| Postal code | Members. Sent without any name to the store search | Firestore. An area cache without names lasts one day | Changed, or home deleted |
| Full address, optional | Members only. Never sent to assistants, Gemini or the store search | Firestore | Removed, or home deleted |
| Location | Never stored with a person. Rounded to about 1 km for the search | An area cache lasts one day | One day |
| Lists and home stock | Members, and assistants a member approved | Firestore | Deleted, or home deleted |
| Activity feed | Members | Firestore | 90 days on the free plan |
| Photos | Anyone who has the photo's long, unguessable link | Cloud Storage | Uploader's account deleted |
| Voice | CartCrew receives only text. The phone's or browser's own speech service handles the sound | Not stored | Not stored |
| What you say or type to look up a dish | Sent to Gemini in CartCrew's own Google Cloud project, with country, store names and distances. No name, phone or address is added | Not saved by CartCrew. Google handles it under its Cloud terms | Not saved by CartCrew |
| What you type to search a product | Sent to Gemini in CartCrew's own Google Cloud project, with country, store names and distances. No name, phone or address is added | Not saved by CartCrew. Google handles it under its Cloud terms | Not saved by CartCrew |
| Phone number and network address, for limits | Nobody | Only as a hash, to count attempts | About a day after the limit ends |
| Item names, for pictures (paused since 2 January 2027, so not sent now) | Sent to Gemini in CartCrew's own Google Cloud project, without a name, phone or home. A Gemini image model then makes the picture from a short description of the thing | The picture is kept under a hash, and shared by all homes | Kept |
| Item names, to group similar things | Sent to Gemini in CartCrew's own Google Cloud project, without a name, phone or home | Only the group, such as "dairy", under a hash. Shared by all homes | Kept, because it names no one |
| Passwords | There are none | | |

**Encryption.** All traffic uses HTTPS. Google encrypts everything in Firestore, Storage, Secret Manager and backups on disk, with keys it manages and rotates. This is encryption at rest, not end-to-end encryption: the owner of the Google project can open the data in the console.

## 3. Protection for each component

| Component | Main risks | Protection |
|---|---|---|
| **Android app** | Lost phone, copied data, fake app | Data sits in the app's private storage, which Android encrypts on current phones. Android backup is off. Signing out clears the saved lists. The APK is signed with a key that exists only in Secret Manager |
| **Web app** | Being loaded inside another site, leaking links | Can't be framed by other sites. Microphone, location and camera are limited to CartCrew itself. Invite links aren't passed to other sites or search engines. The browser keeps an offline copy of your lists until you sign out, so sign out on a shared computer |
| **Authentication** | Code guessing, text message fraud | Five wrong codes lock the number in the app. The server allows 5 texts per number and 30 per network each hour, and only US, UK and Indian numbers |
| **Firestore** | Reading another home's list, changing roles, false credit | Every read and write passes the security rules. Only members see a home. Roles, home codes, invites, tokens and the activity feed can't be written by any phone. Any member can delete an item, and the feed records who did. Sizes and values are checked |
| **Storage** | Large or harmful files | Only JPEG, PNG and WebP up to 5 MB, and only into your own folder |
| **Invites and home codes** | Guessing or reusing a code | Invite links are random, stored as hashes, work once, expire, and only for the invited number. Home codes have about 887 million combinations and 10 tries an hour per account. **Removing someone changes the home code** |
| **Callable functions** | Calls without permission, overuse | Identity, membership and role are checked inside one transaction. Inputs are validated. Costly calls have hourly limits |
| **Assistant gateway** | Stolen tokens, a fake assistant, an assistant going too far | OAuth with PKCE. Tokens are random, stored only as hashes, and tied to one person and named permissions. They work on the home that person has open in the app, and only while they belong to it. Access lasts one hour. Replayed refresh tokens cut the connection, except for Gemini, where Google requires one lasting token. The page shows where the answer goes and says when it can't confirm the name. Membership is checked on every call, so leaving a home or tapping Disconnect works at once. 60 calls a minute |
| **Gemini lookup** | Hidden instructions in text, odd answers | The text is marked as data. The answer must fit a fixed shape and is checked and cut to size. It can't change anything: a person confirms first |
| **Secrets** | Keys leaking through the public code | No key or password is in the code or its history. GitHub scans every change and blocks known kinds of secrets |
| **Publishing** | Someone else publishing | Google accepts only this repository's `main` branch, with a proof that lasts minutes. There is no stored key |
| **Backups** | Losing everything by mistake | The database can't be deleted without first lifting a lock. A daily copy is kept for seven days |
| **Logs** | Personal details in logs | Logs hold home IDs, counts and error text, not names, phone numbers or lists |

## 4. Deleting data

**Delete account** asks for a fresh sign-in, then removes the profile, photos, assistant connections, tokens and sign-in. Shared lists stay with the family, with "Deleted Member" in place of the name. If nobody else is in the home, the whole home goes too. Copies in daily backups disappear within seven days.

## 5. Not done yet

These matter more as CartCrew moves from a family sandbox to the public.

| Gap | Why it matters | When to do it |
|---|---|---|
| The functions' account has Google's broad Editor role | A serious bug in a function could reach more than it needs | Before a public launch |
| No App Check | Scripts that imitate the app are held back by sign-in and limits, not blocked outright | With the Play Store release, because it needs an app installed from there |
| Photo links work for anyone who has the link | A shared link can't be limited to the home | Before a public launch |
| GitHub Actions steps are pinned to versions, not exact copies | A hijacked step could run during publishing | Before a public launch |
| Shop names from Google Maps are kept with a home's list | Google's terms limit how long its map data may be stored | Before a public launch |
| Store logos are their owners' trademarks | A public app may need each owner's permission | Before a public launch |
| No privacy policy or terms | Required by app stores and by privacy laws | Before a public launch |
| No outside security test | The owner's own review misses things | Before a public launch |
| No spending alert set from this repository | Unexpected use could cost money | Now, in Google Cloud Billing under Budgets and alerts |

## 6. How it is checked

`functions/test/rules.test.js` tries to read and change another home's data and must fail. `backend.test.js` covers invites, roles, limits and account deletion. `assistant.test.js` covers stolen and replayed tokens, scopes and disconnecting. All of them run before every publish, and `scripts/check-live.sh` then checks the published app from the outside.
