# Sourced by the other scripts. Needs PROJECT and a signed-in gcloud.
P=$PROJECT
T=$(gcloud auth print-access-token); echo "::add-mask::$T"
# api METHOD URL [BODY] [status codes that also count as done]
api() {
  local out code
  out=$(mktemp)
  code=$(curl -sS -o "$out" -w '%{http_code}' -X "$1" "$2" -H "Authorization: Bearer $T" -H "x-goog-user-project: $P" -H 'Content-Type: application/json' ${3:+-d "$3"})
  if [[ $code != 2* && " ${4:-} " != *" $code "* ]]; then echo "$1 $2 answered $code" >&2; cat "$out" >&2; return 1; fi
  cat "$out"
}
