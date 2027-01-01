#!/usr/bin/env bash
# Shows how assistants' requests were answered lately. Prints no person, token, address or question: the log is public.
set -uo pipefail
P=${PROJECT:?}
echo 'Time, method, status, path without its question part, kind of caller:'
gcloud logging read 'resource.type="cloud_run_revision" resource.labels.service_name="assistantgateway" httpRequest.requestMethod:*' --project "$P" --limit 400 --freshness 6h --format json |
  jq -r 'reverse[] | [(.timestamp | .[11:19]), .httpRequest.requestMethod, .httpRequest.status, (.httpRequest.requestUrl | sub("[?].*"; "") | sub("^https?://[^/]*"; "")),
    ((.httpRequest.userAgent // "none") | if test("curl") then "our check" elif test("Mozilla") then "browser" else .[0:40] end)] | @csv' | grep -v 'our check' || true
echo 'Warnings and errors:'
gcloud logging read 'resource.type="cloud_run_revision" resource.labels.service_name="assistantgateway" severity>=WARNING jsonPayload.message:*' --project "$P" --limit 60 --freshness 6h \
  --format 'csv[no-heading](timestamp.date("%H:%M:%S"),jsonPayload.message,jsonPayload.error,jsonPayload.code)' | cut -c1-250 || true
