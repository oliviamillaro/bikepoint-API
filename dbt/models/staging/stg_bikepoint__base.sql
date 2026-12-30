with base as (
    select * from {{ ref('base_bikepoint__base') }}
),

renamed as (
    select
        id
        , lat
        , lon
        , commonname
        , extract_time
        , modified
        , terminalname
        , install
        , locked
        , installdate
        , removaldate
        , nbbikes
        , nbemptydocks
        , nbdocks
        , nbebikes
        , temporary
        , nbstandardbikes
    from base
)

select * from renamed