#!/usr/bin/env bash
# One-time setup, run by the owner of the Google project in Google Cloud Shell:
#   bash <(curl -fsSL https://raw.githubusercontent.com/vsusa2-oss/CartCrew/main/setup.sh)
# It lets this repository's GitHub Actions deploy to that one project. No key or password is created:
# GitHub proves which repository and branch is asking, and Google accepts only this one.
set -euo pipefail
REPO=vsusa2-oss/CartCrew REPO_ID=1520842158

P="${1:-}"
if [[ -z $P ]]; then
  mapfile -t found < <(gcloud projects list --filter='projectId:cartcrew*' --format='value(projectId)')
  if [[ ${#found[@]} -eq 1 ]]; then P=${found[0]}; else
    gcloud projects list --format='table(projectId,name)'
    read -rp 'Type the project ID of your CartCrew project: ' P </dev/tty
  fi
fi
echo "Setting up $P. This takes about two minutes."
if [[ $(gcloud billing projects describe "$P" --format='value(billingEnabled)') != True ]]; then
  echo "Blaze billing isn't on yet. Open https://console.firebase.google.com/project/$P/usage/details, choose Blaze, then run this again."
  exit 1
fi
N=$(gcloud projects describe "$P" --format='value(projectNumber)')
quiet() { "$@" >/dev/null; }
# A new account or service can take a few seconds to exist everywhere.
retry() { local i; for i in 1 2 3 4 5 6; do quiet "$@" && return; sleep 10; done; echo "Failed: $*"; exit 1; }

services=(aiplatform artifactregistry cloudbilling cloudbuild cloudfunctions cloudresourcemanager cloudscheduler cloudtasks compute eventarc fcm firebase firebaseextensions
  firebasehosting firebaserules firebasestorage firestore iam iamcredentials identitytoolkit logging pubsub run secretmanager serviceusage storage sts)
services=("${services[@]/%/.googleapis.com}")
# Google accepts 20 at a time.
for ((i = 0; i < ${#services[@]}; i += 20)); do quiet gcloud services enable "${services[@]:i:20}" --project "$P"; done
for s in pubsub eventarc; do retry gcloud beta services identity create --service "$s.googleapis.com" --project "$P"; done

grant() { retry gcloud projects add-iam-policy-binding "$P" --member "serviceAccount:$1" --role "roles/$2" --condition None; }
D="github-deploy@$P.iam.gserviceaccount.com"
gcloud iam service-accounts describe "$D" --project "$P" &>/dev/null || quiet gcloud iam service-accounts create github-deploy --project "$P" --display-name 'GitHub deployments'
for r in firebase.admin cloudfunctions.admin run.admin cloudscheduler.admin cloudtasks.admin eventarc.admin pubsub.admin secretmanager.admin artifactregistry.admin \
  identityplatform.admin datastore.owner storage.admin iam.serviceAccountUser serviceusage.serviceUsageAdmin logging.viewer; do grant "$D" "$r"; done

# What the running app itself may do, and what Google's event delivery needs.
R="$N-compute@developer.gserviceaccount.com"
for r in cloudbuild.builds.builder run.invoker eventarc.eventReceiver datastore.user firebaseauth.admin cloudtasks.enqueuer iam.serviceAccountUser firebasecloudmessaging.admin storage.objectAdmin aiplatform.user; do grant "$R" "$r"; done
grant "service-$N@gcp-sa-pubsub.iam.gserviceaccount.com" iam.serviceAccountTokenCreator
grant "service-$N@gcp-sa-eventarc.iam.gserviceaccount.com" eventarc.serviceAgent

W=(--location global --project "$P")
gcloud iam workload-identity-pools describe github "${W[@]}" &>/dev/null || quiet gcloud iam workload-identity-pools create github "${W[@]}"
retry gcloud iam workload-identity-pools describe github "${W[@]}"
gcloud iam workload-identity-pools providers describe cartcrew "${W[@]}" --workload-identity-pool github &>/dev/null || retry gcloud iam workload-identity-pools providers create-oidc cartcrew "${W[@]}" \
  --workload-identity-pool github --issuer-uri https://token.actions.githubusercontent.com --attribute-mapping 'google.subject=assertion.sub,attribute.repository_id=assertion.repository_id' \
  --attribute-condition "assertion.repository_id == '$REPO_ID' && assertion.ref == 'refs/heads/main'"
retry gcloud iam service-accounts add-iam-policy-binding "$D" --project "$P" --role roles/iam.workloadIdentityUser \
  --member "principalSet://iam.googleapis.com/projects/$N/locations/global/workloadIdentityPools/github/attribute.repository_id/$REPO_ID"

echo
echo "All done. $REPO can now deploy to this project."
echo "Copy this line into the chat:   $P $N"
