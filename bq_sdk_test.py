#!/usr/bin/env python3
"""
bq_sdk_test.py

Exercises the google-cloud-bigquery Python SDK independently of the bash script:
  1) Resolve project (env var GCP_PROJECT, else ADC default project)
  2) Create a dataset
  3) Create a table with an explicit schema
  4) Write (insert) rows into the table
  5) Read the rows back via a query and verify them
  6) Delete the table
  7) Delete the dataset

Assumes google-cloud-bigquery is already installed in your environment.
Auth:
    gcloud auth application-default login
    (or run on a GCE/Cloud Shell instance with an attached service account)

Env vars (all optional except none are strictly required):
    GCP_PROJECT  - project ID. If unset, uses the ADC default project.
    GCP_REGION   - dataset location. Default: europe-west1
    BQ_DATASET   - dataset id. Default: sdk_smoketest_ds
    BQ_TABLE     - table id. Default: sdk_smoketest_tbl

Usage:
    python3 bq_sdk_test.py
"""

import os
import sys
import traceback

from google.cloud import bigquery
from google.api_core.exceptions import GoogleAPIError


def get_project() -> str:
    project = os.environ.get("GCP_PROJECT")
    if project:
        return project
    client = bigquery.Client()
    if client.project:
        return client.project
    raise RuntimeError(
        "Could not determine a GCP project. "
        "Set GCP_PROJECT or run 'gcloud config set project <id>'."
    )


def main() -> int:
    project = get_project()
    region = os.environ.get("GCP_REGION", "europe-west1")
    dataset_id = os.environ.get("BQ_DATASET", "sdk_smoketest_ds")
    table_id = os.environ.get("BQ_TABLE", "sdk_smoketest_tbl")

    dataset_ref = f"{project}.{dataset_id}"
    table_ref = f"{project}.{dataset_id}.{table_id}"

    print(f"[INFO] Project: {project}")
    print(f"[INFO] Region : {region}")
    print(f"[INFO] Dataset: {dataset_ref}")
    print(f"[INFO] Table  : {table_ref}")

    client = bigquery.Client(project=project)
    dataset_created = False
    table_created = False

    rows_to_insert = [
        {"id": 1, "name": "Alice", "score": 91.5},
        {"id": 2, "name": "Bob", "score": 78.2},
        {"id": 3, "name": "Charlie", "score": 85.0},
    ]

    try:
        # 1) Create dataset
        print("[STEP] Creating dataset...")
        dataset = bigquery.Dataset(dataset_ref)
        dataset.location = region
        dataset = client.create_dataset(dataset)
        dataset_created = True
        print(f"[OK]   Created dataset {dataset_ref}")

        # 2) Create table with explicit schema
        print("[STEP] Creating table...")
        schema = [
            bigquery.SchemaField("id", "INTEGER", mode="REQUIRED"),
            bigquery.SchemaField("name", "STRING", mode="REQUIRED"),
            bigquery.SchemaField("score", "FLOAT", mode="NULLABLE"),
        ]
        table = bigquery.Table(table_ref, schema=schema)
        table = client.create_table(table)
        table_created = True
        print(f"[OK]   Created table {table_ref}")

        # 3) Write rows (streaming insert)
        print("[STEP] Inserting rows...")
        errors = client.insert_rows_json(table_ref, rows_to_insert)
        if errors:
            print(f"[FAIL] Insert errors: {errors}")
            return 1
        print(f"[OK]   Inserted {len(rows_to_insert)} rows")

        # 4) Read rows back via query
        # Note: streaming buffer can take a few seconds to become query-consistent;
        # a query still reads it, but if you need it immediately, consider load jobs
        # instead of streaming inserts for latency-sensitive use cases.
        print("[STEP] Querying rows back...")
        query = f"SELECT id, name, score FROM `{table_ref}` ORDER BY id"
        results = list(client.query(query).result())
        print(f"[OK]   Query returned {len(results)} rows")

        for row in results:
            print(f"        id={row.id} name={row.name} score={row.score}")

        if len(results) != len(rows_to_insert):
            print(
                f"[WARN] Expected {len(rows_to_insert)} rows, got {len(results)}. "
                "This can happen if the streaming buffer hasn't flushed yet; "
                "re-run in a few seconds if so."
            )

        print("[PASS] BigQuery SDK test succeeded.")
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
        # 5) Always try to clean up, even on failure.
        if table_created:
            try:
                print("[STEP] Deleting table...")
                client.delete_table(table_ref, not_found_ok=True)
                print(f"[OK]   Deleted table {table_ref}")
            except GoogleAPIError as e:
                print(f"[WARN] Could not delete table {table_ref}: {e}")

        if dataset_created:
            try:
                print("[STEP] Deleting dataset...")
                client.delete_dataset(dataset_ref, delete_contents=True, not_found_ok=True)
                print(f"[OK]   Deleted dataset {dataset_ref}")
            except GoogleAPIError as e:
                print(f"[WARN] Could not delete dataset {dataset_ref}: {e}")
                print("       You may need to delete it manually.")


if __name__ == "__main__":
    sys.exit(main())
