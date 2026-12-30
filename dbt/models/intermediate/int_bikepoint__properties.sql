with base as (
    select * from {{ ref('stg_bikepoint__base') }}
)

select
    id
    , install
    , locked
    , temporary
    , installdate
    , removaldate
    , min(extract_time) as valid_from
    , to_date('9999-12-31') as valid_to
from base
group by 1, 2, 3, 4, 5, 6