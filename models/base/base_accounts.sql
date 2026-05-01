with source as (
    select * from {{ source('clearbank_raw', 'accounts') }}
)

select
    account_id,
    customer_id,
    account_type,
    currency,
    status         as account_status,
    opened_date,
    closed_date,
    created_at,
    updated_at
from source
