# CartCrew

One shopping list for the whole family, on Android, iPhone and the web.

- `app/` Flutter app. `lib/main.dart` is the real app and `lib/main_demo.dart` runs without a server.
- `functions/` Cloud Functions, and the tools that Claude, ChatGPT, Gemini and Siri share.
- `hosting/` Plain web pages, including the one where someone approves an assistant.
- `firestore.rules`, `storage.rules` Who may read and change what.

**[Architecture and data flow diagrams](docs/ARCHITECTURE.md)** · **[Security and privacy](docs/SECURITY.md)**

## Connect Firebase

1. Create a project in the [Firebase console](https://console.firebase.google.com) with an ID starting with `cartcrew`, and choose the Blaze plan.
2. In a fork, change `REPO` and `REPO_ID` in `setup.sh` to your repository.
3. In [Cloud Shell](https://shell.cloud.google.com/?show=terminal), run `bash <(curl -fsSL https://raw.githubusercontent.com/vsusa2-oss/CartCrew/main/setup.sh)`.
4. Put the project ID and number it prints in `deploy.env` as `PROJECT=` and `PROJECT_NUMBER=`, and push to `main`. GitHub Actions tests, deploys, and adds an installable `CartCrew.apk` under Releases.
5. For Google sign-in, turn on Google under Authentication in the console.

No key or password is stored anywhere in this repository. Invitation texts through Twilio and Google Places search stay off until their secrets are set in Secret Manager.

## Work on it

```
cd functions && npm ci && npm run build && npm test   # needs Java 21
cd app && flutter test
cd app && flutter run -d chrome -t lib/main_demo.dart
```
