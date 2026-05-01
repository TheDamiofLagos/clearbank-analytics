with source as (
    select * from {{ source('clearbank_raw', 'loan_repayments') }}
)

select
    repayment_id,
    loan_id,
    customer_id,
    repayment_date,
    amount         as repayment_amount,
    status         as repayment_status,
    created_at,
    updated_at
from source
