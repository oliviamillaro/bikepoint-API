with raw as (
    select * from {{ source('bikepoint', 'raw') }}
),

unnest as (
    select
        json:id::varchar as id
        , json:lat::float as lat
        , json:lon::float as lon
        , json:commonName::varchar as commonname
        , try_to_timestamp(split_part(filename, '.', 1), 'yyyy-mm-dd hh-mi-ss') as extract_time
        , json:additionalProperties::variant as additionalproperties
    from raw
),

flatten as (
    select
        id
        , lat
        , lon
        , commonname
        , extract_time
        , value:key::varchar as key
        , value:value::varchar as value
        , value:modified::timestamp as modified
    from unnest
    , lateral flatten(additionalproperties, outer => true)
)

select
    id
    , lat
    , lon
    , commonname
    , extract_time
    , modified
    , terminalname
    , installed::boolean as install
    , locked::boolean as locked
    , try_to_date(installdate) as installdate
    , try_to_date(removaldate) as removaldate
    , nbbikes::int as nbbikes
    , nbemptydocks::int as nbemptydocks
    , nbdocks::int as nbdocks
    , nbebikes::int as nbebikes
    , temporary::boolean as temporary
    , nbstandardbikes::int as nbstandardbikes
from flatten
pivot (
    max(value) for key in (
        'TerminalName' as terminalname
        , 'Installed' as installed
        , 'Locked' as locked
        , 'InstallDate' as installdate
        , 'RemovalDate' as removaldate
        , 'NbBikes' as nbbikes
        , 'NbEmptyDocks' as nbemptydocks
        , 'NbDocks' as nbdocks
        , 'NbEBikes' as nbebikes
        , 'Temporary' as temporary
        , 'NbStandardBikes' as nbstandardbikes
    )
)