with source as (
    select * from {{ source('clearbank_raw', 'loans') }}
)

select
    loan_id,
    customer_id,
    product_type,
    applied_amount,
    approved_amount,
    disbursed_amount,
    status             as loan_status,
    application_date,
    approval_date,
    disbursement_date,
    created_at,
    updated_at
from source
