# BikePoint API: Extract, Load, and Transform

The goal for the data at the end: Being able to show BikePoint availabilities over time, or the "Popular Times", so you know when you should or shouldn't try to park or rent a bike from a specific BikePoint.

## Local Setup

- **Clone the Repository:** The repository was created on GitHub, cloned locally using **GitHub Desktop**, and opened directly in VS Code.
- **Environment Setup (PowerShell):** A Python virtual environment (`.venv`) was created via a PowerShell terminal in VS Code, and the required dependencies (`requests`, `boto3`, and `python-dotenv`) were installed from `requirements.txt`.
- **Configuration & Security:** A `.env` file was added to the root directory to store the AWS credentials (and API credentials, if applicable), and `.gitignore` was updated to exclude `.venv/`, `data/`, `logs/`, and `.env`.

## Extract Stage

The extraction module (`modules/extract_function.py`) is responsible for retrieving live docking station availability data from the open TfL BikePoint API (`https://api.tfl.gov.uk/BikePoint/`) and saving it locally as a JSON snapshot ready for upload.

Instead of using hardcoded values, the function accepts configuration settings from `main.py` and includes error handling and logging. The extraction process is broken down into the following steps:

- **Dynamic File Naming & Directory Setup:** Receives a formatted run timestamp (`YYYY-MM-DD HH-MM-SS`) from `main.py`, creates the local `data/` directory if it does not already exist (`os.makedirs`), and saves each response to `data/{timestamp}.json`.
- **API Request & Status Code Handling:** Calls the open BikePoint endpoint via the `requests` library (no API key required) inside a `while` loop. Successful `2xx` responses proceed to file saving, while `3xx` and `4xx` responses are logged as errors and exit immediately without retrying.
- **Retry Logic:** Catches `5xx` server errors (and any other unexpected status codes) and retries up to 3 times (`max_attempts = 3`) with a 10-second cooldown (`delay=10`) between attempts before logging a warning and returning `False`.
- **Safe File Writing & Logging:** Parses the response with `response.json()` and writes it to disk inside a `try/except` block so file-saving failures are caught cleanly. Each step is recorded via Python's `logging` module into timestamped log files under `logs/`, and the function returns `True` or `False` so `main.py` knows whether to proceed to the load stage.

_(Note: The `modules/extract_function.py` file contains line-by-line comments to help understand exactly how the code works.)_

## Load Stage

The loading stage transfers the extracted local JSON files into an AWS S3 bucket and ingests them into Snowflake, ready for transformation. The process consists of three main parts:

- **AWS Bucket Setup:**
  - **Storage & Security:** Created an AWS S3 bucket with server-side encryption to store the raw BikePoint JSON snapshots.
  - **Access Management:** Configured IAM permissions with an IAM User (whose access keys are stored securely in the .env file locally and in Kestra for automated runs) for the Python upload script, and an IAM Role to establish a trust relationship with Snowflake.

- **Python Loading Script (`modules/load_function.py`):**
  - **Automated Uploads:** Uses the `boto3` library to connect to AWS S3. The script loops through the local `data/` directory and uploads each JSON file to the S3 bucket using its original filename.
  - **Logging & Cleanup:** Logs each successful upload via Python's `logging` module and deletes the local copy using `os.remove` once uploaded.
  - _(Note: The `modules/load_function.py` file contains comments explaining how the upload function works.)_

- **Snowflake Integration:**
  - **Storage Integration:** Created a `STORAGE INTEGRATION` to link Snowflake to S3, passing the generated Snowflake details from `DESC INTEGRATION` back into the AWS IAM Role trust policy.
  - **External Stage:** Set up an external `STAGE` pointing to the S3 bucket with an inline `JSON` `FILE_FORMAT` (`STRIP_OUTER_ARRAY = TRUE`, `ALLOW_DUPLICATE = FALSE`). Because the BikePoint API returns all docking stations inside a single outer JSON array, stripping that outer array loads each docking station as its own row.
  - **Raw Table & Snowpipe Setup:** Created a `raw` landing table with a `VARIANT` column (`json`) for each station payload and a `STRING` column (`filename`) populated from `metadata$filename` (which preserves the extraction timestamp). After validating the load with an initial `COPY INTO`, automated ingestion was configured using a Snowpipe (`auto_ingest = true`).

## Code Modularisation

Once the standalone extract and load scripts were tested (archived in `archive/`), the code was split into reusable modules inside the `modules/` folder and coordinated by a central script (`main.py`). At runtime, `main.py` generates the run timestamp (`YYYY-MM-DD HH-MM-SS`), initialises timestamped logging in the `logs/` folder, loads AWS credentials from environment variables, and controls the pipeline flow using a `True`/`False` check so the upload only runs if extraction succeeds.

The reusable modules are:

- **`modules/extract_function.py`:** Contains `extract_to_json()`, which calls the TfL BikePoint API, handles HTTP status codes and retries, and saves the live snapshot to `data/{timestamp}.json`.
- **`modules/load_function.py`:** Contains `load_to_s3()`, which connects to AWS S3 using `boto3`, uploads all JSON files from `data/`, logs each upload, and deletes the local copies.

## Orchestration & Automation

To automate data collection and warehouse ingestion, scheduled runs and event-driven loading were configured across Kestra and Snowflake:

- **Kestra Workflow:**
  - **15-Minute Schedule:** Configured to run automatically every 15 minutes (`cron: "*/15 * * * *"`, `UTC`), capturing frequent availability snapshots throughout the day. Missed schedule recovery is disabled (`recoverMissedSchedules: NONE`) so the workflow does not attempt to backfill historical intervals after a pause, as the BikePoint API only returns live availability.
  - **Automated Python Execution:** Clones the GitHub repository into a clean working directory, spins up an isolated Python 3.12 container, installs packages from `requirements.txt`, and executes `python main.py`.
  - **Secrets Management:** AWS credentials and the target bucket name (`AWS_ACCESS_KEY`, `AWS_SECRET_ACCESS_KEY`, and `AWS_BUCKET_NAME`) are stored securely in Kestra and injected as environment variables at runtime.

- **Snowflake Snowpipe:**
  - **Auto-Ingest Pipe:** Created with `auto_ingest = true` to continuously load newly uploaded JSON files from the external stage into the `raw` table.
  - **AWS S3 Event Notifications:** Configured S3 bucket notifications to alert Snowflake's notification queue whenever a new JSON file arrives, triggering ingestion automatically while avoiding duplicate loads of previously ingested filenames.

## Transform Stage (Snowflake)

Once the raw JSON payloads land in Snowflake via Snowpipe, an incremental SQL pipeline (`snowflake_transformations.sql`) flattens the docking station snapshots and models them into reporting tables for availability analysis. All layers are materialised as tables so Snowflake Streams can track row-level changes without re-parsing raw JSON on every query.

- **Base Layer (`raw` -> `bikepoint_basetable`):**
  - **JSON Flattening & Pivoting:** Extracts top-level station fields (`id`, `lat`, `lon`, `commonName`), derives `extract_time` from `filename`, flattens `additionalProperties` using `LATERAL FLATTEN`, and pivots key attributes (such as `NbBikes`, `NbEBikes`, `NbEmptyDocks`, `NbDocks`, and `TerminalName`) into columns.
  - **Incremental Refresh:** Tracked by `raw_stream` and refreshed via `base_refresh()`, inserting new snapshots inside a transaction with rollback on error.
- **Silver Layer (`bikepoint_basetable` -> `bikepoint_fact`, `bikepoint_dim_properties`, `bikepoint_dim_location`):**
  - **Fact Table (`bikepoint_fact`):** Stores bike and dock counts per station and `extract_time` snapshot, alongside `modified`.
  - **Dimension Tables:** Separates hardware and docking status (`bikepoint_dim_properties`) from station names and coordinates (`bikepoint_dim_location`), maintained with `MERGE` statements in `silver_refresh()` after staging `base_stream` in a temporary table.
- **Gold Layer (`bikepoint_fact` + `bikepoint_dim_location` -> `bikepoint_hourly_availability`):**
  - **Popular Times Aggregation:** Converts `extract_time` from `UTC` to `Europe/London` and aggregates `day`, `hour_of_day`, average bike/dock counts, average percentage full (`DIV0`), and snapshot counts. Updated incrementally in `gold_refresh()` using `fact_stream`.
- **Task Chaining:** `run_base_refresh`, `run_silver_refresh`, and `run_gold_refresh` are chained with `AFTER` dependencies and guarded by `SYSTEM$STREAM_HAS_DATA(...)` so empty runs do not waste compute.

_(Note: The `snowflake_transformations.sql` script contains the full SQL for more detail.)_
