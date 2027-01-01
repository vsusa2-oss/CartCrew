#!/usr/bin/env bash
# Creates what `firebase deploy` expects to find. Safe to run again: everything that exists is left alone.
# Needs PROJECT and a signed-in gcloud.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/api.sh

gcloud firestore databases describe --project "$P" &>/dev/null || gcloud firestore databases create --project "$P" --location nam5 --quiet
# The database can't be deleted by accident, and each day's copy is kept for a week.
gcloud firestore databases update --database '(default)' --project "$P" --delete-protection --quiet >/dev/null || echo '::warning::Delete protection could not be switched on.'
[[ -n $(gcloud firestore backups schedules list --database '(default)' --project "$P" --format 'value(name)') ]] \
  || gcloud firestore backups schedules create --database '(default)' --project "$P" --recurrence daily --retention 7d --quiet >/dev/null || echo '::warning::Daily backups could not be switched on.'

api GET "https://firebasestorage.googleapis.com/v1alpha/projects/$P/defaultBucket" '' 404 | grep -q '"bucket"' \
  || api POST "https://firebasestorage.googleapis.com/v1alpha/projects/$P/defaultBucket" '{"location":"US-CENTRAL1"}' 409 >/dev/null

# Gemini, which turns a dish into ingredients, and Google Maps, which knows the shops near a home.
gcloud services enable aiplatform.googleapis.com places.googleapis.com --project "$P" --quiet

# Sign-in by phone and email link. Google needs one tap in the console, because Google creates its own credentials there.
api POST "https://identitytoolkit.googleapis.com/v2/projects/$P/identityPlatform:initializeAuth" '{}' '400 409' >/dev/null
api PATCH "https://identitytoolkit.googleapis.com/admin/v2/projects/$P/config?updateMask=signIn.phoneNumber.enabled,signIn.email,smsRegionConfig" \
  "{\"signIn\":{\"phoneNumber\":{\"enabled\":true},\"email\":{\"enabled\":true,\"passwordRequired\":false}},\"smsRegionConfig\":{\"allowlistOnly\":{\"allowedRegions\":[\"US\",\"GB\",\"IN\"]}}}" >/dev/null

# The web app, and the address it lives at.
apps() { api GET "https://firebase.googleapis.com/v1beta1/projects/$P/webApps" | jq -r '.apps[0].appId // empty'; }
if [[ -z $(apps) ]]; then
  api POST "https://firebase.googleapis.com/v1beta1/projects/$P/webApps" '{"displayName":"CartCrew"}' >/dev/null
  for _ in {1..20}; do [[ -n $(apps) ]] && break; sleep 3; done
fi
api POST "https://firebasehosting.googleapis.com/v1beta1/projects/$P/sites?siteId=$P" '{}' '400 409' >/dev/null
api PATCH "https://firebasehosting.googleapis.com/v1beta1/projects/$P/sites/$P?updateMask=appId" "{\"appId\":\"$(apps)\"}" >/dev/null

# The salt is made here once and never shown. The rest switch optional services off until someone sets them.
secret() { gcloud secrets describe "$1" --project "$P" &>/dev/null || gcloud secrets create "$1" --project "$P" --replication-policy automatic --data-file=- --quiet; }
openssl rand -hex 32 | tr -d '\n' | secret PHONE_HASH_SALT
for s in TWILIO_ACCOUNT_SID TWILIO_AUTH_TOKEN TWILIO_FROM PLACES_API_KEY; do printf unset | secret "$s"; done
echo "PUBLIC_URL=https://$P.web.app" > functions/.env
