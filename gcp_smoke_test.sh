#!/usr/bin/env bash
#
# gcp_smoke_test.sh
#
# Independently exercises:
#   1) Cloud Storage: create bucket -> curl a doc -> upload -> delete bucket
#   2) BigQuery:      create dataset -> create table -> curl a csv -> load -> delete table -> delete dataset
#
# Each section is wrapped so a failure in one does NOT stop the other from running,
# and a clear PASS/FAIL summary is printed at the end.
#
# ---------------------------------------------------------------------------
# PROJECT
# ---------------------------------------------------------------------------
#   GCP_PROJECT is now auto-detected from the active gcloud config
#   (equivalent to `gcloud config get-value project`) if not already set.
#   To override, either export it manually or switch your active gcloud config:
#     export GCP_PROJECT="my-project-id"
#     gcloud config set project my-project-id
#
# OPTIONAL ENV VARS (sane defaults provided)
# ---------------------------------------------------------------------------
#   export GCP_REGION="europe-west1"          # region/location for bucket + dataset
#   export GCS_BUCKET_NAME="${GCP_PROJECT}-smoketest-$(date +%s)"
#   export BQ_DATASET="smoketest_ds"
#   export BQ_TABLE="smoketest_tbl"
#   export DOC_URL="https://www.gutenberg.org/cache/epub/1342/pg1342.txt"   # sample text doc
#   export CSV_URL="https://storage.googleapis.com/cloud-samples-data/bigquery/us-states/us-states.csv"
#
# ---------------------------------------------------------------------------
# USAGE
# ---------------------------------------------------------------------------
#   chmod +x gcp_smoke_test.sh
#   ./gcp_smoke_test.sh                       # uses `gcloud config get-value project`
#   GCP_PROJECT=my-project-id ./gcp_smoke_test.sh   # or override explicitly
#
# Run only one part:
#   ./gcp_smoke_test.sh storage
#   ./gcp_smoke_test.sh bq
# (no argument = run both)
#
set -uo pipefail

# --------------------------- Config / defaults ------------------------------
# If GCP_PROJECT isn't set, auto-detect it from the active gcloud config.
if [[ -z "${GCP_PROJECT:-}" ]]; then
  GCP_PROJECT="$(gcloud config get-value project --quiet 2>/dev/null || true)"
fi

if [[ -z "${GCP_PROJECT:-}" || "${GCP_PROJECT}" == "(unset)" ]]; then
  echo "ERROR: Could not determine a GCP project." >&2
  echo "Either export GCP_PROJECT=your-project-id, or run: gcloud config set project your-project-id" >&2
  exit 1
fi

GCP_REGION="${GCP_REGION:-europe-west1}"
GCS_BUCKET_NAME="${GCS_BUCKET_NAME:-${GCP_PROJECT}-smoketest-$(date +%s)}"
BQ_DATASET="${BQ_DATASET:-smoketest_ds}"
BQ_TABLE="${BQ_TABLE:-smoketest_tbl}"
DOC_URL="${DOC_URL:-https://www.gutenberg.org/cache/epub/1342/pg1342.txt}"
CSV_URL="${CSV_URL:-https://storage.googleapis.com/cloud-samples-data/bigquery/us-states/us-states.csv}"

WORKDIR="$(mktemp -d)"
DOC_FILE="${WORKDIR}/sample_doc.txt"
CSV_FILE="${WORKDIR}/sample.csv"

STORAGE_RESULT="SKIPPED"
BQ_RESULT="SKIPPED"

# --------------------------- Helpers -----------------------------------------
log()   { printf '[%s] %s\n' "$(date +'%H:%M:%S')" "$1"; }
ok()    { printf '  \xE2\x9C\x94 %s\n' "$1"; }        # ✔
fail()  { printf '  \xE2\x9C\x98 %s\n' "$1" >&2; }    # ✘

check_bin() {
  command -v "$1" >/dev/null 2>&1 || { fail "Required command '$1' not found in PATH."; return 1; }
}

cleanup() {
  rm -rf "${WORKDIR}"
}
trap cleanup EXIT

# --------------------------- Storage test -------------------------------------
run_storage_test() {
  log "=== STORAGE TEST START (bucket: gs://${GCS_BUCKET_NAME}) ==="
  local step_failed=0

  check_bin gsutil || { STORAGE_RESULT="FAIL (gsutil missing)"; return 1; }
  check_bin curl   || { STORAGE_RESULT="FAIL (curl missing)"; return 1; }

  log "1/4 Creating bucket..."
  if gsutil mb -p "${GCP_PROJECT}" -l "${GCP_REGION}" "gs://${GCS_BUCKET_NAME}" 2>&1; then
    ok "Bucket gs://${GCS_BUCKET_NAME} created."
  else
    fail "Could not create bucket gs://${GCS_BUCKET_NAME}."
    STORAGE_RESULT="FAIL (bucket creation)"
    return 1
  fi

  log "2/4 Downloading sample document from ${DOC_URL}..."
  if curl -fsSL "${DOC_URL}" -o "${DOC_FILE}"; then
    ok "Downloaded to ${DOC_FILE} ($(wc -c < "${DOC_FILE}") bytes)."
  else
    fail "curl failed to download ${DOC_URL}."
    step_failed=1
  fi

  if [[ $step_failed -eq 0 ]]; then
    log "3/4 Uploading document to bucket..."
    if gsutil cp "${DOC_FILE}" "gs://${GCS_BUCKET_NAME}/sample_doc.txt" 2>&1; then
      ok "Uploaded gs://${GCS_BUCKET_NAME}/sample_doc.txt"
    else
      fail "Upload to bucket failed."
      step_failed=1
    fi
  fi

  log "4/4 Deleting bucket (and contents)..."
  if gsutil rm -r "gs://${GCS_BUCKET_NAME}" 2>&1; then
    ok "Bucket gs://${GCS_BUCKET_NAME} deleted."
  else
    fail "Could not delete bucket gs://${GCS_BUCKET_NAME}. You may need to remove it manually."
    step_failed=1
  fi

  if [[ $step_failed -eq 0 ]]; then
    STORAGE_RESULT="PASS"
  else
    STORAGE_RESULT="FAIL (see log above)"
  fi
  log "=== STORAGE TEST END: ${STORAGE_RESULT} ==="
}

# --------------------------- BigQuery test ------------------------------------
run_bq_test() {
  log "=== BIGQUERY TEST START (dataset: ${BQ_DATASET}, table: ${BQ_TABLE}) ==="
  local step_failed=0
  local table_ref="${GCP_PROJECT}:${BQ_DATASET}.${BQ_TABLE}"

  check_bin bq   || { BQ_RESULT="FAIL (bq missing)"; return 1; }
  check_bin curl || { BQ_RESULT="FAIL (curl missing)"; return 1; }

  log "1/6 Creating dataset..."
  if bq --project_id="${GCP_PROJECT}" mk --dataset --location="${GCP_REGION}" "${GCP_PROJECT}:${BQ_DATASET}" 2>&1; then
    ok "Dataset ${BQ_DATASET} created."
  else
    fail "Could not create dataset ${BQ_DATASET}."
    BQ_RESULT="FAIL (dataset creation)"
    return 1
  fi

  log "2/6 Downloading sample CSV from ${CSV_URL}..."
  if curl -fsSL "${CSV_URL}" -o "${CSV_FILE}"; then
    ok "Downloaded to ${CSV_FILE} ($(wc -l < "${CSV_FILE}") lines)."
  else
    fail "curl failed to download ${CSV_URL}."
    step_failed=1
  fi

  log "3/6 Creating table (schema inferred from CSV header)..."
  if [[ $step_failed -eq 0 ]]; then
    if bq --project_id="${GCP_PROJECT}" mk --table "${table_ref}" 2>&1; then
      ok "Empty table ${BQ_TABLE} created."
    else
      fail "Could not create table ${BQ_TABLE}."
      step_failed=1
    fi
  fi

  log "4/6 Loading CSV into table..."
  if [[ $step_failed -eq 0 ]]; then
    if bq --project_id="${GCP_PROJECT}" load \
        --source_format=CSV \
        --skip_leading_rows=1 \
        --autodetect \
        --replace \
        "${table_ref}" \
        "${CSV_FILE}" 2>&1; then
      ok "CSV loaded into ${BQ_TABLE}."
    else
      fail "Load job failed."
      step_failed=1
    fi
  fi

  log "5/6 Deleting table..."
  if bq --project_id="${GCP_PROJECT}" rm -f -t "${table_ref}" 2>&1; then
    ok "Table ${BQ_TABLE} deleted."
  else
    fail "Could not delete table ${BQ_TABLE}."
    step_failed=1
  fi

  log "6/6 Deleting dataset..."
  if bq --project_id="${GCP_PROJECT}" rm -f -d "${GCP_PROJECT}:${BQ_DATASET}" 2>&1; then
    ok "Dataset ${BQ_DATASET} deleted."
  else
    fail "Could not delete dataset ${BQ_DATASET}. You may need to remove it manually."
    step_failed=1
  fi

  if [[ $step_failed -eq 0 ]]; then
    BQ_RESULT="PASS"
  else
    BQ_RESULT="FAIL (see log above)"
  fi
  log "=== BIGQUERY TEST END: ${BQ_RESULT} ==="
}

# --------------------------- Main ---------------------------------------------
MODE="${1:-all}"

log "Using project: ${GCP_PROJECT} (auto-detected via 'gcloud config get-value project' unless GCP_PROJECT was exported) | region: ${GCP_REGION}"

case "${MODE}" in
  storage)
    run_storage_test
    ;;
  bq)
    run_bq_test
    ;;
  all)
    run_storage_test
    run_bq_test
    ;;
  *)
    echo "Usage: $0 [storage|bq|all]"
    exit 2
    ;;
esac

# --------------------------- Summary -------------------------------------------
echo
echo "================ SUMMARY ================"
echo "Storage test : ${STORAGE_RESULT}"
echo "BigQuery test: ${BQ_RESULT}"
echo "==========================================="

# Exit non-zero if anything that ran actually failed
if [[ "${STORAGE_RESULT}" == FAIL* || "${BQ_RESULT}" == FAIL* ]]; then
  exit 1
fi
exit 0
