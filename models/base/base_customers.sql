with source as (
    select * from {{ source('clearbank_raw', 'customers') }}
)

select
    customer_id,
    first_name,
    last_name,
    email,
    phone_number,
    date_of_birth,
    address_line_1,
    address_line_2,
    city,
    country,
    kyc_status,
    created_at,
    updated_at
from source
