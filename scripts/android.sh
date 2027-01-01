#!/usr/bin/env bash
# Gets the Android app ready to build for this project: its Firebase settings and its signing key.
# The key is made once and lives only in the project's Secret Manager. Needs PROJECT and a signed-in gcloud.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/api.sh
OUT=${RUNNER_TEMP:-$(mktemp -d)} F=https://firebase.googleapis.com/v1beta1/projects/$P

if ! gcloud secrets describe ANDROID_SIGNING --project "$P" &>/dev/null; then
  password=$(openssl rand -hex 24)
  keytool -genkeypair -keystore "$OUT/new.p12" -storetype PKCS12 -alias cartcrew -keyalg RSA -keysize 4096 -validity 10950 -dname 'CN=CartCrew' -storepass "$password" 2>/dev/null
  jq -n --arg password "$password" --arg keystore "$(base64 -w0 "$OUT/new.p12")" '{$password, $keystore}' | gcloud secrets create ANDROID_SIGNING --project "$P" --replication-policy automatic --data-file=- --quiet
fi
signing=$(gcloud secrets versions access latest --secret ANDROID_SIGNING --project "$P")
password=$(jq -r .password <<<"$signing"); echo "::add-mask::$password"
jq -r .keystore <<<"$signing" | base64 -d > "$OUT/cartcrew.p12"
printf 'storeFile=%s\npassword=%s\n' "$OUT/cartcrew.p12" "$password" > app/android/key.properties
# print SHA1 or SHA256 as Google writes them, AA:BB:CC
sha() { keytool -exportcert -keystore "$OUT/cartcrew.p12" -alias cartcrew -storepass "$password" 2>/dev/null | openssl dgst "-$1" -c | sed 's/.*= *//' | tr a-f A-F; }

app() { api GET "$F/androidApps" | jq -r '.apps[]? | select(.packageName == "app.cartcrew") | .appId'; }
if [[ -z $(app) ]]; then
  api POST "$F/androidApps" '{"packageName":"app.cartcrew","displayName":"CartCrew Android"}' >/dev/null
  for _ in {1..20}; do [[ -n $(app) ]] && break; sleep 3; done
fi
ID=$(app)
# Google checks that sign-in comes from an app signed with this key.
have=$(api GET "$F/androidApps/$ID/sha")
for kind in 1 256; do
  hash=$(sha "sha$kind" | tr -d :)
  grep -qi "$hash" <<<"$have" || api POST "$F/androidApps/$ID/sha" "{\"shaHash\":\"$hash\",\"certType\":\"SHA_$kind\"}" 409 >/dev/null
done

config=$(api GET "$F/androidApps/$ID/config" | jq -r .configFileContents | base64 -d)
google=$(api GET "https://identitytoolkit.googleapis.com/admin/v2/projects/$P/defaultSupportedIdpConfigs/google.com" '' 404 | jq -r '.clientId // empty')
[[ -n $google ]] || echo '::warning::Google sign-in is off, so its button will not work in the app.'
c() { jq -r "$1" <<<"$config"; }
jq -n --arg key "$(c '.client[0].api_key[0].current_key')" --arg id "$ID" --arg sender "$(c .project_info.project_number)" --arg project "$P" \
  --arg bucket "$(c '.project_info.storage_bucket // empty')" --arg google "$google" '{FIREBASE_API_KEY: $key, FIREBASE_APP_ID: $id, FIREBASE_SENDER_ID: $sender,
  FIREBASE_PROJECT_ID: $project, FIREBASE_STORAGE_BUCKET: $bucket, FIREBASE_AUTH_DOMAIN: ($project + ".firebaseapp.com"), GOOGLE_SERVER_CLIENT_ID: $google,
  PUBLIC_URL: ("https://" + $project + ".web.app")}' > app/firebase.env.json
# Firebase reads these before any Dart code runs, for instance when a notification wakes the app.
cat > app/android/app/src/main/res/values/firebase.xml <<XML
<resources>
    <string name="google_app_id" translatable="false">$ID</string>
    <string name="gcm_defaultSenderId" translatable="false">$(c .project_info.project_number)</string>
    <string name="google_api_key" translatable="false">$(c '.client[0].api_key[0].current_key')</string>
    <string name="project_id" translatable="false">$P</string>
    <string name="google_storage_bucket" translatable="false">$(c '.project_info.storage_bucket // empty')</string>
</resources>
XML
# Tells Android that links to the site may open the app.
if [[ -d dist ]]; then
  mkdir -p dist/.well-known
  jq -n --arg sha "$(sha sha256)" '[{relation: ["delegate_permission/common.handle_all_urls"], target: {namespace: "android_app", package_name: "app.cartcrew", sha256_cert_fingerprints: [$sha]}}]' > dist/.well-known/assetlinks.json
fi
