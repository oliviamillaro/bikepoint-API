with fact as (
    select * from {{ ref('int_bikepoint__fact') }}
),

locations as (
    select * from {{ ref('int_bikepoint__locations') }}
)

select
    l.commonname
    , l.lat
    , l.lon
    , convert_timezone('UTC', 'Europe/London', f.extract_time)::date as day
    , hour(convert_timezone('UTC', 'Europe/London', f.extract_time)) as hour_of_day
    , round(avg(f.nbbikes), 1) as avg_bikes
    , round(avg(f.nbstandardbikes), 1) as avg_standard_bikes
    , round(avg(f.nbebikes), 1) as avg_ebikes
    , round(avg(f.nbemptydocks), 1) as avg_empty_docks
    , round(100 * avg(div0(f.nbbikes, f.nbbikes + f.nbemptydocks)), 1) as avg_pct_full
    , count(*) as snapshots
from fact f
inner join locations l
    on f.id = l.id
group by l.commonname, l.lat, l.lon, day, hour_of_day
order by day, hour_of_day