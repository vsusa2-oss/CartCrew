#!/usr/bin/env bash
# Asks the published planItems for a real dish, as a throwaway account that is deleted again. Needs PROJECT and a signed-in gcloud.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/api.sh
I=https://identitytoolkit.googleapis.com/v1
K=$(curl -fsS "https://$P.web.app/__/firebase/init.json" | jq -r .apiKey)
W=$(openssl rand -hex 16); echo "::add-mask::$W"
U=$(api POST "$I/projects/$P/accounts" "{\"email\":\"check-$RANDOM$RANDOM@example.com\",\"password\":\"$W\"}")
[[ $(api GET "https://identitytoolkit.googleapis.com/admin/v2/projects/$P/config" | jq .signIn.phoneNumber.enabled) == true ]] && echo 'Phone sign-in is on' || echo 'WRONG: phone sign-in is off'
id=$(jq -r .localId <<<"$U")
trap 'api POST "$I/projects/$P/accounts:delete" "{\"localId\":\"$id\"}" >/dev/null' EXIT
S=$(curl -sS "$I/accounts:signInWithPassword?key=$K" -H 'Content-Type: application/json' -d "{\"email\":$(jq .email <<<"$U"),\"password\":\"$W\",\"returnSecureToken\":true}" | jq -r '.idToken // empty')
[[ -n $S ]] || { echo 'The throwaway account could not sign in.'; exit 1; }
echo "::add-mask::$S"
for at in US/78701 IN/560001 IN/400050 'GB/LS1 4AP'; do
  curl -sS -m 70 "https://us-central1-$P.cloudfunctions.net/getNearbyStores" -H "Authorization: Bearer $S" -H 'Content-Type: application/json' -d "{\"data\":{\"country\":\"${at%%/*}\",\"postalCode\":\"${at#*/}\",\"radiusMeters\":12000}}" \
    | jq -r --arg at "$at" '"Stores near \($at): " + if .result then "\(.result.stores | length), such as \([.result.stores[:4][] | "\(.name) (\(.distanceMeters) m)"] | join(", "))" else "failed: \(.)" end'
done
echo 'Recent store lookup problems:'
gcloud logging read 'resource.labels.service_name=("getnearbystores" OR "planitems" OR "assistantgateway") severity>=WARNING jsonPayload.error:*' --project "$P" --limit 15 --freshness 12h \
  --format 'csv[no-heading](timestamp.date("%H:%M:%S"),jsonPayload.message,jsonPayload.error)' | cut -c1-300 || true
# Generic names only. The pictures go in the log so that a person can look at them.
N=(Banana Onions Bread Apples Rice Biryani Shoes 'Denim jacket' Clothes Paneer 'Garam masala' Milk 'Toilet paper' Paracetamol 'AA batteries' 'Kala chana' Coriander Atta 'Dish soap' 'T-shirt')
curl -sS -m 130 "https://us-central1-$P.cloudfunctions.net/findPictures" -H "Authorization: Bearer $S" -H 'Content-Type: application/json' \
  -d "$(jq -cn '{data:{names:$ARGS.positional}}' --args "${N[@]}")" | jq -c '.result // .'
echo 'Product search, from made-up homes that are deleted again:'
fn() { curl -sS -m 70 "https://us-central1-$P.cloudfunctions.net/$1" -H "Authorization: Bearer $S" -H 'Content-Type: application/json' -d "$2"; }
# Deleting the account deletes its homes too, and needs a sign-in from the last five minutes.
sign_in() { S=$(curl -sS "$I/accounts:signInWithPassword?key=$K" -H 'Content-Type: application/json' -d "{\"email\":$(jq .email <<<"$U"),\"password\":\"$W\",\"returnSecureToken\":true}" | jq -r .idToken); echo "::add-mask::$S"; }
trap 'sign_in; fn deleteAccount "{\"data\":{}}" | jq -c "if .result then \"Test homes deleted\" else . end"; api POST "$I/projects/$P/accounts:delete" "{\"localId\":\"$id\"}" >/dev/null || true' EXIT
for at in 'US/78613/banana,milk,cloth,denim jacket,medicine,toor dal,asdfgh' 'IN/560001/banana,medicine'; do
  IFS=/ read -r c z qs <<<"$at"
  fn createHousehold "$(jq -cn --arg c "$c" --arg z "$z" '{data:{name:"Live check",country:$c,postalCode:$z}}')" | jq -r 'if .result then "Home made" else . end'
  IFS=, read -ra list <<<"$qs"
  for q in "${list[@]}"; do
    fn searchProducts "$(jq -cn --arg t "$q" '{data:{text:$t}}')" \
      | jq -r --arg q "$q" --arg c "$c" '"== \($q) (\($c))", (if .result then .result.products[] | "\(.name) | \(.details) | \(.units | join(", ")) | sizes: \(.sizes | join(", ")) | \(.stores | length) shops: \(.stores | map(.name) | join(", "))" else "failed: \(.)" end)' || echo "== $q: no answer"
  done
done
echo 'Where things stand in a shop:'
G=(Tomatoes Coriander 'Coriander powder' Bhindi 'Curry leaves' Lemons Bananas 'Toor dal' 'Basmati rice' 'Chia seeds' 'Kala chana' Atta Besan Milk Eggs Paneer Dahi Ghee 'Almond milk' 'Coconut milk' 'Chicken thighs' Salmon Naan
  Pasta Maggi 'Olive oil' 'Garam masala' Jaggery 'Peanut butter' 'Haldiram bhujia' Crisps 'Apple juice' Chai 'Ice cream' 'Frozen peas' 'Toilet paper' 'Dish soap' Paracetamol Nappies 'Cat food' 'Denim jacket' 'AA batteries' 'दूध' Asdfgh)
curl -sS -m 70 "https://us-central1-$P.cloudfunctions.net/findAisles" -H "Authorization: Bearer $S" -H 'Content-Type: application/json' \
  -d "$(jq -cn '{data:{names:$ARGS.positional}}' --args "${G[@]}")" \
  | jq -r '(.result.aisles // error(tostring)) as $a | [$ARGS.positional, $a] | transpose | group_by(.[1])[] | "\(.[0][1] // "no answer"): \(map(.[0]) | join(", "))"' --args "${G[@]}"
echo 'Recent picture lookups, without what was asked:'
gcloud logging read 'resource.labels.service_name=("findpictures" OR "drawwaiting") (severity>=WARNING OR httpRequest.requestMethod="POST")' --project "$P" --limit 60 --freshness 6h \
  --format 'csv[no-heading](timestamp.date("%H:%M:%S"),severity,httpRequest.status,httpRequest.latency,jsonPayload.error,textPayload)' | cut -c1-300 || true
echo '::group::Pictures'
for n in "${N[@]}"; do
  h=$(printf %s "${n,,}" | sha256sum | cut -c1-24)
  curl -sS -H "Authorization: Bearer $S" "https://firestore.googleapis.com/v1/projects/$P/databases/(default)/documents/pictures/$h" | jq -r --arg n "$n" '"picture|\($n)|\(.fields.credit.stringValue // .error.status // "no photo")|\(.fields.bytes.bytesValue // "")"' || echo "picture|$n|missing|"
done
echo '::endgroup::'
for try in 1 2 3; do
  R=$(curl -sS -m 70 "https://us-central1-$P.cloudfunctions.net/planItems" -H "Authorization: Bearer $S" -H 'Content-Type: application/json' -d '{"data":{"text":"purchase butter chicken and get a denim jacket"}}')
  if jq -e '.result.items | length > 4' <<<"$R" >/dev/null 2>&1; then jq -r '.result.items[] | [.name, .qty, .dish, .category] | map(. // "-") | join(" | ")' <<<"$R"
    for said in "the item that's required for Pani Puri for chicken curry as well as from butter chicken" 'KarCancelNextKalanaJana DalSaab GDania Nebo' 'sorry about today add' 'buy paneer as Costco'; do
      echo "== $said"
      curl -sS -m 70 "https://us-central1-$P.cloudfunctions.net/planItems" -H "Authorization: Bearer $S" -H 'Content-Type: application/json' -d "$(jq -n --arg t "$said" '{data:{text:$t}}')" \
        | jq -r '(.result // .) | "question: \(.question)", ((.items // [])[] | [.name, .qty, .dish, .newStore] | map(. // "-") | join(" | "))'
    done
    exit
  fi
  echo "Try $try: ${R:0:300}"; sleep 20
done
echo 'Roles of the account that runs the app:'
api POST "https://cloudresourcemanager.googleapis.com/v1/projects/$P:getIamPolicy" '{}' | jq -r '.bindings[] | select(any(.members[]; test("^serviceAccount:[0-9]+-compute@"))) | .role' || true
gcloud logging read 'resource.labels.service_name="planitems" severity>=ERROR' --project "$P" --limit 3 --freshness 10m --format 'value(textPayload,jsonPayload.error,jsonPayload.message)' || true
exit 1
