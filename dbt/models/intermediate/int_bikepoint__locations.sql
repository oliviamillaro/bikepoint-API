with base as (
    select * from {{ ref('stg_bikepoint__base') }}
)

select distinct
    id
    , commonname
    , lat
    , lon
    , terminalname
from base