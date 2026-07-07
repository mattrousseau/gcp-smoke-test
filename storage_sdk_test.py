#!/usr/bin/env python3
"""
storage_sdk_test.py

Exercises the google-cloud-storage Python SDK independently of the bash script:
  1) Resolve project (env var GCP_PROJECT, else ADC default project)
  2) Create a bucket
  3) Upload a small in-memory document as a blob
  4) Read the blob back and verify its contents
  5) Delete the bucket (and its contents)

Assumes google-cloud-storage is already installed in your environment.
Auth:
    gcloud auth application-default login
    (or run on a GCE/Cloud Shell instance with an attached service account)

Env vars (all optional except none are strictly required):
    GCP_PROJECT       - project ID. If unset, uses the ADC default project.
    GCP_REGION        - bucket location. Default: europe-west1
    GCS_BUCKET_NAME   - bucket name. Default: <project>-sdk-smoketest-<timestamp>

Usage:
    python3 storage_sdk_test.py
"""

import os
import sys
import time
import traceback

from google.cloud import storage
from google.api_core.exceptions import GoogleAPIError


def get_project() -> str:
    project = os.environ.get("GCP_PROJECT")
    if project:
        return project
    # Fall back to whatever Application Default Credentials resolves to.
    client = storage.Client()
    if client.project:
        return client.project
    raise RuntimeError(
        "Could not determine a GCP project. "
        "Set GCP_PROJECT or run 'gcloud config set project <id>'."
    )


def main() -> int:
    project = get_project()
    region = os.environ.get("GCP_REGION", "europe-west1")
    bucket_name = os.environ.get(
        "GCS_BUCKET_NAME", f"{project}-sdk-smoketest-{int(time.time())}"
    )
    blob_name = "sample_doc.txt"
    sample_content = "Hello from the google-cloud-storage Python SDK!\n"

    print(f"[INFO] Project: {project}")
    print(f"[INFO] Region : {region}")
    print(f"[INFO] Bucket : gs://{bucket_name}")

    client = storage.Client(project=project)
    bucket = None

    try:
        # 1) Create bucket
        print("[STEP] Creating bucket...")
        bucket = client.create_bucket(bucket_name, location=region)
        print(f"[OK]   Created gs://{bucket.name}")

        # 2) Upload a document
        print("[STEP] Uploading document...")
        blob = bucket.blob(blob_name)
        blob.upload_from_string(sample_content, content_type="text/plain")
        print(f"[OK]   Uploaded gs://{bucket_name}/{blob_name}")

        # 3) Read it back
        print("[STEP] Reading document back...")
        read_blob = bucket.blob(blob_name)
        downloaded = read_blob.download_as_text()
        print(f"[OK]   Read back {len(downloaded)} chars")

        if downloaded == sample_content:
            print("[OK]   Content matches what was uploaded.")
        else:
            print("[FAIL] Content mismatch!")
            print(f"        expected: {sample_content!r}")
            print(f"        got     : {downloaded!r}")
            return 1

        print("[PASS] Storage SDK test succeeded.")
        return 0

    except GoogleAPIError as e:
        print(f"[FAIL] Google API error: {e}")
        traceback.print_exc()
        return 1
    except Exception as e:
        print(f"[FAIL] Unexpected error: {e}")
        traceback.print_exc()
        return 1
    finally:
        # 4) Always try to clean up, even on failure.
        if bucket is not None:
            try:
                print("[STEP] Deleting bucket (with contents)...")
                bucket.delete(force=True)
                print(f"[OK]   Deleted gs://{bucket_name}")
            except GoogleAPIError as e:
                print(f"[WARN] Could not delete bucket gs://{bucket_name}: {e}")
                print("       You may need to delete it manually.")


if __name__ == "__main__":
    sys.exit(main())
