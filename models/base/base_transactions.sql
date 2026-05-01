with source as (
    select * from {{ source('clearbank_raw', 'transactions') }}
)

select
    transaction_id,
    account_id,
    customer_id,
    transaction_date,
    transaction_type,
    amount         as transaction_amount,
    currency,
    description,
    created_at
from source
