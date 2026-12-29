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
