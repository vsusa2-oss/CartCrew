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
echo 'Shops and items combined:'
gcloud logging read 'resource.type="cloud_run_revision" (jsonPayload.message=("Shops combined" OR "Shops with one name kept apart" OR "Items combined") OR (resource.labels.service_name="tidyhomes" severity>=ERROR))' --project "$P" --limit 20 --freshness 6h \
  --format 'csv[no-heading](timestamp.date("%H:%M:%S"),resource.labels.service_name,jsonPayload.message,jsonPayload.combined,jsonPayload.shops,jsonPayload.error)' | cut -c1-250 || true
echo 'Runs of tidyHomes:'
gcloud logging read 'resource.type="cloud_run_revision" resource.labels.service_name="tidyhomes"' --project "$P" --limit 15 --freshness 2h \
  --format 'csv[no-heading](timestamp.date("%H:%M:%S"),severity,httpRequest.status,jsonPayload.message,jsonPayload.error,textPayload)' | cut -c1-250 || true
