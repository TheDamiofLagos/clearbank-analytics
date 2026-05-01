# ASSUMPTIONS.md

This file documents all assumptions made across both phases of the ClearBank dbt
project. Every assumption must be traceable to a corresponding model, test, or
design decision. Vague or undocumented assumptions will be penalised.

---

## Layer Architecture

This project deviates from dbt's official recommended layer naming and adopts
the following custom convention:

| Layer       | Folder            | Purpose                                                  |
|-------------|-------------------|----------------------------------------------------------|
| base        | models/base/      | 1:1 mirror of source tables. Rename columns only.        |
| prep        | models/prep/      | Data preparation — casting, formatting, cleaning, logic  |
| dimensional | models/dimensional/ | Star schema — dims, facts, snapshots                   |
| present     | models/present/   | Consumer-facing models that answer business questions    |

This maps conceptually to dbt's staging → intermediate → marts pattern but uses
naming that is more intuitive to the business and team.

---

## Dimensional Design

- **Business Processes Identified**: Three core business processes were identified:
  1. Account transactions       → `fct_transactions`
  2. Loan disbursements         → `fct_loan_disbursements`
  3. Loan repayments            → `fct_loan_repayments`

  Disbursement was identified as a separate process from repayments because it
  represents a different event (capital deployed vs. capital recovered), answers
  different business questions (credit operations, treasury deployment), and is
  owned by different stakeholders. Embedding disbursement attributes inside
  `fct_loan_repayments` would corrupt the grain of that table.

- **Grain of `fct_transactions`**: One row represents one transaction event on
  one account on one date. A reversal is treated as a separate row with a
  negative amount and `transaction_type = 'reversal'`.

- **Grain of `fct_loan_disbursements`**: One row represents one disbursement
  event against one loan. Since each loan has exactly one disbursement, this
  fact table has one row per disbursed loan. Materialised as a full refresh
  table — not incremental — because volume is low and proportional to loan book
  size, not daily throughput.

- **Grain of `fct_loan_repayments`**: One row represents one repayment event
  against one loan on one date. Updated or reversed repayments are handled via
  `delete+insert`.

- **`dim_customers` — Type 2**: Customer attributes such as address, contact
  information, and KYC status can change over time. Regulatory compliance
  requires a full audit trail. Type 2 was chosen to preserve history.

- **`dim_accounts` — Type 1**: Account type and status are stable after
  creation. Type 1 (overwrite) is sufficient.

- **`dim_loan` — Type 1**: Loan product type and original amount do not change
  after disbursement. Loan status is tracked separately via `snap_loan_status`.
  Type 1 was chosen.

- **`dim_date` — Static (Type 0)**: Date attributes never change. Generated
  once, never updated.

- **Conformed Dimensions**: `dim_customers` and `dim_date` are conformed —
  shared as foreign keys across all three fact tables. This ensures consistent
  customer and date filtering across all subject areas.

---

## Source Data

### `raw.customers`
- Columns: `customer_id` (PK), `first_name`, `last_name`, `email`,
  `phone_number`, `date_of_birth`, `address_line_1`, `address_line_2`, `city`,
  `country`, `kyc_status`, `created_at`, `updated_at`
- `kyc_status` accepted values: `pending`, `verified`, `rejected`
- `customer_id` is unique and never null
- `updated_at` is the reliable timestamp used for snapshot tracking

### `raw.accounts`
- Columns: `account_id` (PK), `customer_id` (FK), `account_type`, `currency`,
  `status`, `opened_date`, `closed_date`, `created_at`, `updated_at`
- `account_type` accepted values: `current`, `savings`
- `status` accepted values: `active`, `dormant`, `closed`
- `closed_date` is null for all active accounts

### `raw.transactions`
- Columns: `transaction_id` (PK), `account_id` (FK), `customer_id` (FK),
  `transaction_date`, `transaction_type`, `amount`, `currency`, `description`,
  `created_at`
- `transaction_type` accepted values: `debit`, `credit`, `reversal`
- `amount` is always a positive number; direction is inferred from
  `transaction_type`
- A transaction cannot have `transaction_type = 'reversal'` and a positive
  balance impact simultaneously — enforced via singular test
- `transaction_id` is unique and immutable once created

### `raw.loans`
- Columns: `loan_id` (PK), `customer_id` (FK), `product_type`,
  `applied_amount`, `approved_amount`, `disbursed_amount`, `status`,
  `application_date`, `approval_date`, `disbursement_date`, `created_at`,
  `updated_at`
- `status` accepted values: `applied`, `approved`, `disbursed`, `closed`,
  `defaulted`
- Status transitions are linear:
  `applied → approved → disbursed → closed / defaulted`
- A loan cannot revert from `closed` to any earlier status — not enforced by
  a guard but documented as a known data quality expectation
- `disbursed_amount` is null when `status = 'applied'` or `status = 'approved'`
- `updated_at` is the reliable timestamp used for snapshot tracking

### `raw.loan_repayments`
- Columns: `repayment_id` (PK), `loan_id` (FK), `customer_id` (FK),
  `repayment_date`, `amount`, `status`, `created_at`, `updated_at`
- `status` accepted values: `successful`, `reversed`, `pending`
- A repayment amount cannot exceed the outstanding loan balance at time of
  repayment — enforced via singular test
- Reversed repayments remain in the table with `status = 'reversed'` and are
  excluded from all balance calculations

### `raw.cards`
- Columns: `card_id` (PK), `account_id` (FK), `customer_id` (FK), `card_type`,
  `status`, `issued_date`, `expiry_date`, `created_at`, `updated_at`
- `card_type` accepted values: `debit`
- `status` accepted values: `active`, `blocked`, `expired`, `cancelled`
- One customer may hold multiple cards across multiple accounts

---

## Business Logic

- **`loan_health_flag`** (in `present_loan_health`):
  - `on_track`  — last successful repayment within 30 days AND balance > 0
  - `at_risk`   — no successful repayment in 31–60 days AND balance > 0
  - `defaulted` — no successful repayment in 60+ days AND balance > 0,
                   OR `loan.status = 'defaulted'`
  - Excluded    — outstanding balance = 0 (fully repaid loans)

- **Transaction volume window** (`present_customer_360`): 90-day volume uses
  `current_date - 90`. Only `debit` and `credit` types included; reversals
  excluded.

- **Active loan definition** (`present_customer_360`): A loan is active if
  `status = 'disbursed'`. Loans with status `applied` or `approved` are
  excluded from the active loan count.

- **Outstanding loan balance**:
  `disbursed_amount - SUM(amount WHERE status = 'successful')`

- **`approval_to_disbursement_days`** (`fct_loan_disbursements`): Calculated
  as `disbursement_date - approval_date`. Only loans with
  `status IN ('disbursed', 'closed', 'defaulted')` appear in this fact table.

- **KYC status in `present_customer_360`**: Only the current KYC status is
  surfaced (`dbt_valid_to IS NULL` from `snap_customers`). Full history is not
  exposed in this model.

---

## Incremental Strategy

- **`fct_transactions`**
  - Strategy: `delete+insert`
  - Unique key: `transaction_id`
  - Rationale: Transactions can be reversed or corrected after initial load.
    Append-only would produce phantom records in aggregations.
  - Filter: `WHERE created_at > (SELECT MAX(created_at) FROM {{ this }})`

- **`fct_loan_repayments`**
  - Strategy: `delete+insert`
  - Unique key: `repayment_id`
  - Rationale: Repayment status can change post-load (e.g. a reversal updates
    status from `successful` to `reversed`). `delete+insert` ensures only the
    latest state is present.
  - Filter: `WHERE updated_at > (SELECT MAX(updated_at) FROM {{ this }})`

- **`fct_loan_disbursements`**
  - Strategy: Full refresh (`table` materialisation)
  - Rationale: One disbursement per loan. Volume is proportional to the loan
    book, not daily transaction throughput. Full refresh is simpler and
    sufficient for this table.

---

## Date Dimension

- **Date range**: `2015-01-01` to `2030-12-31`
- **Rationale**: 2015 covers historical data from ClearBank's founding. 2030
  provides coverage for long-dated loan maturity horizons.
- **Columns**: `date_day`, `week_number`, `month_number`, `month_name`,
  `quarter`, `year`, `day_of_week`, `day_name`, `is_weekend`, `is_month_start`,
  `is_month_end`, `is_quarter_end`
- **Generation**: Built using `dbt_utils.date_spine()`. No seed file used to
  avoid committing large static files to the repository.