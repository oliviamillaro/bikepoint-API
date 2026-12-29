/* ============================================================================
   BIKEPOINT AVAILABILITY PIPELINE (SNOWFLAKE)
   Architecture: Bronze (raw) -> Base (bikepoint_basetable)
                 -> Silver (bikepoint_fact, bikepoint_dim_properties, bikepoint_dim_location)
                 -> Gold (bikepoint_hourly_availability)
   Automation:   Snowpipe -> Streams, Stored Procedures, and Chained Tasks
   ============================================================================ */

/* ============================================================================
   SECTION 1: INITIAL TABLE BUILDS (BACKFILL FROM RAW)
   ============================================================================ */

-- 1.1 Base Layer: Flatten and pivot raw JSON from S3
CREATE OR REPLACE TABLE bikepoint_basetable AS
WITH unnest AS (
    SELECT
        json:id::VARCHAR AS id
        ,json:lat::FLOAT AS lat
        ,json:lon::FLOAT AS lon
        ,json:commonName::VARCHAR AS commonName
        ,TRY_TO_TIMESTAMP(SPLIT_PART(filename, '.', 1), 'yyyy-mm-dd hh-mi-ss') AS extract_time
        ,json:additionalProperties::VARIANT AS additional_properties
    FROM raw
),
flattened_CTE AS (
    SELECT
        id
        ,lat
        ,lon
        ,commonName
        ,extract_time
        ,value:key::VARCHAR AS key
        ,value:value::VARCHAR AS value
        ,value:modified::TIMESTAMP AS modified
    FROM unnest,
    LATERAL FLATTEN(additional_properties, OUTER => TRUE)
)
SELECT
    id
    ,lat
    ,lon
    ,commonName
    ,extract_time
    ,modified
    ,TerminalName
    ,Temporary::BOOLEAN AS Temporary
    ,NbBikes::INT AS NbBikes
    ,NbEBikes::INT AS NbEBikes
    ,Installed::BOOLEAN AS Installed
    ,Locked::BOOLEAN AS Locked
    ,NbDocks::INT AS NbDocks
    ,NbStandardBikes::INT AS NbStandardBikes
    ,TRY_TO_DATE(RemovalDate) AS RemovalDate
    ,NbEmptyDocks::INT AS NbEmptyDocks
    ,TRY_TO_DATE(InstallDate) AS InstallDate
FROM flattened_CTE
PIVOT (
    MAX(value) FOR key IN (
        'Temporary'
        ,'NbBikes'
        ,'NbEBikes'
        ,'Installed'
        ,'Locked'
        ,'NbDocks'
        ,'NbStandardBikes'
        ,'RemovalDate'
        ,'NbEmptyDocks'
        ,'InstallDate'
        ,'TerminalName'
    )
);

-- 1.2 Silver Layer: Fact table
CREATE OR REPLACE TABLE bikepoint_fact AS
SELECT
    id
    ,extract_time
    ,modified
    ,nbbikes
    ,nbdocks
    ,nbebikes
    ,nbemptydocks
    ,nbstandardbikes
FROM bikepoint_basetable;

-- 1.3 Silver Layer: Properties dimension table
CREATE OR REPLACE TABLE bikepoint_dim_properties AS
SELECT
    id
    ,installed
    ,installdate
    ,removaldate
    ,locked
    ,temporary
    ,MIN(extract_time) AS valid_from
    ,TO_DATE('9999-12-31') AS valid_to
FROM bikepoint_basetable
GROUP BY 1, 2, 3, 4, 5, 6;

-- 1.4 Silver Layer: Location dimension table
CREATE OR REPLACE TABLE bikepoint_dim_location AS
SELECT DISTINCT
    id
    ,commonname
    ,lat
    ,lon
    ,terminalname
FROM bikepoint_basetable;

-- 1.5 Gold Layer: Hourly availability ("Popular Times")
CREATE OR REPLACE TABLE bikepoint_hourly_availability AS
SELECT
    l.commonname
    ,l.lat
    ,l.lon
    ,CONVERT_TIMEZONE('UTC', 'Europe/London', f.extract_time)::DATE AS day
    ,HOUR(CONVERT_TIMEZONE('UTC', 'Europe/London', f.extract_time)) AS hour_of_day
    ,ROUND(AVG(f.nbbikes), 1) AS avg_bikes
    ,ROUND(AVG(f.nbstandardbikes), 1) AS avg_standard_bikes
    ,ROUND(AVG(f.nbebikes), 1) AS avg_ebikes
    ,ROUND(AVG(f.nbemptydocks), 1) AS avg_empty_docks
    ,ROUND(100 * AVG(DIV0(f.nbbikes, f.nbbikes + f.nbemptydocks)), 1) AS avg_pct_full
    ,COUNT(*) AS snapshots
FROM bikepoint_fact f
INNER JOIN bikepoint_dim_location l
    ON f.id = l.id
GROUP BY l.commonname, l.lat, l.lon, day, hour_of_day;

/* ============================================================================
   SECTION 2: STREAMS
   ============================================================================ */

CREATE OR REPLACE STREAM raw_stream ON TABLE raw;
CREATE OR REPLACE STREAM base_stream ON TABLE bikepoint_basetable;
CREATE OR REPLACE STREAM fact_stream ON TABLE bikepoint_fact;

/* ============================================================================
   SECTION 3: STORED PROCEDURES
   ============================================================================ */

CREATE OR REPLACE PROCEDURE base_refresh()
RETURNS VARCHAR
LANGUAGE SQL
AS
$$
BEGIN
    BEGIN TRANSACTION;

        INSERT INTO bikepoint_basetable
        WITH unnest AS (
            SELECT
                json:id::VARCHAR AS id
                ,json:lat::FLOAT AS lat
                ,json:lon::FLOAT AS lon
                ,json:commonName::VARCHAR AS commonName
                ,TRY_TO_TIMESTAMP(SPLIT_PART(filename, '.', 1), 'yyyy-mm-dd hh-mi-ss') AS extract_time
                ,json:additionalProperties::VARIANT AS additional_properties
            FROM raw_stream
        ),
        flattened_CTE AS (
            SELECT
                id
                ,lat
                ,lon
                ,commonName
                ,extract_time
                ,value:key::VARCHAR AS key
                ,value:value::VARCHAR AS value
                ,value:modified::TIMESTAMP AS modified
            FROM unnest,
            LATERAL FLATTEN(additional_properties, OUTER => TRUE)
        )
        SELECT
            id
            ,lat
            ,lon
            ,commonName
            ,extract_time
            ,modified
            ,TerminalName
            ,Temporary::BOOLEAN AS Temporary
            ,NbBikes::INT AS NbBikes
            ,NbEBikes::INT AS NbEBikes
            ,Installed::BOOLEAN AS Installed
            ,Locked::BOOLEAN AS Locked
            ,NbDocks::INT AS NbDocks
            ,NbStandardBikes::INT AS NbStandardBikes
            ,TRY_TO_DATE(RemovalDate) AS RemovalDate
            ,NbEmptyDocks::INT AS NbEmptyDocks
            ,TRY_TO_DATE(InstallDate) AS InstallDate
        FROM flattened_CTE
        PIVOT (
            MAX(value) FOR key IN (
                'Temporary'
                ,'NbBikes'
                ,'NbEBikes'
                ,'Installed'
                ,'Locked'
                ,'NbDocks'
                ,'NbStandardBikes'
                ,'RemovalDate'
                ,'NbEmptyDocks'
                ,'InstallDate'
                ,'TerminalName'
            )
        );

    COMMIT;
    RETURN 'Base table successfully refreshed';

EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;
END;
$$;

CREATE OR REPLACE PROCEDURE silver_refresh()
RETURNS VARCHAR
LANGUAGE SQL
AS
$$
BEGIN
    BEGIN TRANSACTION;

        CREATE OR REPLACE TEMPORARY TABLE base_stream_temp AS
        SELECT * FROM base_stream;

        INSERT INTO bikepoint_fact
        SELECT
            id
            ,extract_time
            ,modified
            ,nbbikes
            ,nbdocks
            ,nbebikes
            ,nbemptydocks
            ,nbstandardbikes
        FROM base_stream_temp;

        MERGE INTO bikepoint_dim_properties AS target
        USING (
            SELECT
                id
                ,installed
                ,installdate
                ,removaldate
                ,locked
                ,temporary
                ,MIN(extract_time) AS valid_from
                ,TO_DATE('9999-12-31') AS valid_to
            FROM base_stream_temp
            GROUP BY 1, 2, 3, 4, 5, 6
        ) AS source
        ON target.id = source.id
        WHEN MATCHED THEN
            UPDATE SET
                target.installed = source.installed
                ,target.installdate = source.installdate
                ,target.removaldate = source.removaldate
                ,target.locked = source.locked
                ,target.temporary = source.temporary
        WHEN NOT MATCHED THEN
            INSERT (id, installed, installdate, removaldate, locked, temporary, valid_from, valid_to)
            VALUES (source.id, source.installed, source.installdate, source.removaldate, source.locked, source.temporary, source.valid_from, source.valid_to);

        MERGE INTO bikepoint_dim_location AS target
        USING (
            SELECT DISTINCT
                id
                ,commonname
                ,lat
                ,lon
                ,terminalname
            FROM base_stream_temp
        ) AS source
        ON target.id = source.id
        WHEN MATCHED THEN
            UPDATE SET
                target.commonname = source.commonname
                ,target.lat = source.lat
                ,target.lon = source.lon
                ,target.terminalname = source.terminalname
        WHEN NOT MATCHED THEN
            INSERT (id, commonname, lat, lon, terminalname)
            VALUES (source.id, source.commonname, source.lat, source.lon, source.terminalname);

    COMMIT;
    RETURN 'Silver tables successfully refreshed';

EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;
END;
$$;

CREATE OR REPLACE PROCEDURE gold_refresh()
RETURNS VARCHAR
LANGUAGE SQL
AS
$$
BEGIN
    BEGIN TRANSACTION;

        MERGE INTO bikepoint_hourly_availability AS target
        USING (
            SELECT
                l.commonname
                ,l.lat
                ,l.lon
                ,CONVERT_TIMEZONE('UTC', 'Europe/London', f.extract_time)::DATE AS day
                ,HOUR(CONVERT_TIMEZONE('UTC', 'Europe/London', f.extract_time)) AS hour_of_day
                ,ROUND(AVG(f.nbbikes), 1) AS avg_bikes
                ,ROUND(AVG(f.nbstandardbikes), 1) AS avg_standard_bikes
                ,ROUND(AVG(f.nbebikes), 1) AS avg_ebikes
                ,ROUND(AVG(f.nbemptydocks), 1) AS avg_empty_docks
                ,ROUND(100 * AVG(DIV0(f.nbbikes, f.nbbikes + f.nbemptydocks)), 1) AS avg_pct_full
                ,COUNT(*) AS snapshots
            FROM bikepoint_fact f
            INNER JOIN bikepoint_dim_location l
                ON f.id = l.id
            WHERE f.id IN (
                SELECT DISTINCT id
                FROM fact_stream
                WHERE id IS NOT NULL
            )
            GROUP BY l.commonname, l.lat, l.lon, day, hour_of_day
        ) AS source
        ON target.commonname = source.commonname
        AND target.day = source.day
        AND target.hour_of_day = source.hour_of_day
        WHEN MATCHED THEN
            UPDATE SET
                target.lat = source.lat
                ,target.lon = source.lon
                ,target.avg_bikes = source.avg_bikes
                ,target.avg_standard_bikes = source.avg_standard_bikes
                ,target.avg_ebikes = source.avg_ebikes
                ,target.avg_empty_docks = source.avg_empty_docks
                ,target.avg_pct_full = source.avg_pct_full
                ,target.snapshots = source.snapshots
        WHEN NOT MATCHED THEN
            INSERT (
                commonname, lat, lon, day, hour_of_day, avg_bikes,
                avg_standard_bikes, avg_ebikes, avg_empty_docks, avg_pct_full, snapshots
            )
            VALUES (
                source.commonname, source.lat, source.lon, source.day, source.hour_of_day,
                source.avg_bikes, source.avg_standard_bikes, source.avg_ebikes,
                source.avg_empty_docks, source.avg_pct_full, source.snapshots
            );

    COMMIT;
    RETURN 'Gold table successfully refreshed';

EXCEPTION
    WHEN OTHER THEN
        ROLLBACK;
        RAISE;
END;
$$;

/* ============================================================================
   SECTION 4: TASKS
   ============================================================================ */

CREATE OR REPLACE TASK run_base_refresh
    WAREHOUSE = <YOUR_WAREHOUSE>
    WHEN SYSTEM$STREAM_HAS_DATA('raw_stream')
AS
    CALL base_refresh();

CREATE OR REPLACE TASK run_silver_refresh
    WAREHOUSE = <YOUR_WAREHOUSE>
    AFTER run_base_refresh
    WHEN SYSTEM$STREAM_HAS_DATA('base_stream')
AS
    CALL silver_refresh();

CREATE OR REPLACE TASK run_gold_refresh
    WAREHOUSE = <YOUR_WAREHOUSE>
    AFTER run_silver_refresh
    WHEN SYSTEM$STREAM_HAS_DATA('fact_stream')
AS
    CALL gold_refresh();

ALTER TASK run_gold_refresh RESUME;
ALTER TASK run_silver_refresh RESUME;
ALTER TASK run_base_refresh RESUME;