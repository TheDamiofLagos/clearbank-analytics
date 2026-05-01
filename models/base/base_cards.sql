with source as (
    select * from {{ source('clearbank_raw', 'cards') }}
)

select
    card_id,
    account_id,
    customer_id,
    card_type,
    status         as card_status,
    issued_date,
    expiry_date,
    created_at,
    updated_at
from source
