#!/usr/bin/env bash
# Checks a published CartCrew from the outside. Sends no texts and changes no data. Usage: check-live.sh https://PROJECT.web.app
set -uo pipefail
S=$1 bad=0
expect() { if grep -qE -- "$2" <<<"$3"; then echo "ok    $1"; else echo "WRONG $1: ${3:0:400}"; bad=1; fi; }
get() { curl -sS -m 30 "$@" 2>&1; }
expect 'app page' 'flutter_bootstrap' "$(get "$S/")"
expect 'invite link opens the app' 'flutter_bootstrap' "$(get "$S/join/abc")"
expect 'app code' '^200' "$(get -o /dev/null -w '%{http_code}' "$S/main.dart.js")"
C=$(get "$S/__/firebase/init.json"); expect 'project settings' '"appId"' "$C"
expect 'sign-in library' '^200' "$(get -o /dev/null -w '%{http_code}' "$S/__/firebase/12.19.0/firebase-auth-compat.js")"
K=$(jq -r .apiKey <<<"$C") P=$(jq -r .projectId <<<"$C") A=https://identitytoolkit.googleapis.com/v1
J=(-H 'Content-Type: application/json')
expect 'phone sign-in is on' 'CAPTCHA|RECAPTCHA|INVALID_APP_CREDENTIAL' "$(get "${J[@]}" "$A/accounts:sendVerificationCode?key=$K" -d '{"phoneNumber":"+15125550100","recaptchaToken":"none"}')"
expect 'Google sign-in is on' 'accounts.google.com' "$(get "${J[@]}" "$A/accounts:createAuthUri?key=$K" -d "{\"providerId\":\"google.com\",\"continueUri\":\"https://$P.firebaseapp.com/__/auth/handler\"}")"
for f in createHousehold sendPhoneInvite acceptInvite getPendingInvites getNearbyStores planItems manageMember; do
  expect "server: $f" 'UNAUTHENTICATED' "$(get "${J[@]}" "https://us-central1-$P.cloudfunctions.net/$f" -d '{"data":{}}')"
done
expect 'assistant address' "\"issuer\":\"$S\"" "$(get "$S/.well-known/oauth-authorization-server")"
expect 'assistant calls need sign-in' '^401' "$(get -o /dev/null -w '%{http_code}' -X POST "$S/mcp")"
expect 'lists are private' 'PERMISSION_DENIED|403' "$(get "https://firestore.googleapis.com/v1/projects/$P/databases/(default)/documents/households")"
exit $bad
