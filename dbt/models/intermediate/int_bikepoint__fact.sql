with base as (
    select * from {{ ref('stg_bikepoint__base') }}
)

select
    id
    , extract_time
    , modified
    , nbbikes
    , nbdocks
    , nbebikes
    , nbemptydocks
    , nbstandardbikes
from base