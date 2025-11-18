# 📦 Profiler Overview

**Profiler** is a full-featured **dbt-native data profiling framework for Amazon Redshift**, designed specifically for **wide tables**.  
It computes column-level statistics, numeric distributions, outliers, varchar characteristics, entropy, and Top-3 value breakdowns — all inside dbt, with **no external dependencies**.

Profiler works on **individual tables**, **lists of tables**, and **SQL models**, and stores results in a unified profiling table for analysis, monitoring, and comparison. It can be used either through the **`profiling` materialization** or by calling the macros directly.

This package is particularly useful for analyzing **data drift in *wide* (300–500 columns) but *short* (fewer rows) tables**.  
For very large tables (hundreds of millions of rows), the functionality should be limited to metrics such as **nulls and uniqueness** (configured via `exclude_stats_*`) to maintain performance. See the example below.

Working in organizations with long histories of undocumented schema changes and evolving business processes, I needed a reliable way to determine what is currently used versus what is leftover technical debt. The approach is to generate multiple profiles of the same table over time (e.g., full dataset, current year, previous year) and compare them to identify:

- 📉 **Columns no longer used** (populated last year but empty not this year)  
- 📈 **Newly populated attributes** (used this year but not previously)  
- 🧹 **Columns that are technically present but functionally obsolete**

**Profiler** was created because **dbt_profiler** (data-mie/dbt_profiler) consistently failed on Salesforce-derived Redshift tables, producing obscure errors. The root issue was that the package attempted to profile all ~500 columns in a **single giant query**, which Redshift does not handle well. (The package may work fine on other warehouses.)

The core design principle of **Profiler** is **column batching**.  
The framework automatically:

- determines available / configured columns  
- splits them into batches using `max_columns_per_batch`  
- materializes the dataset to a temporary table for consistency  
- computes statistics batch-by-batch to avoid Redshift query limits

This approach makes profiling **fast**, **reliable**, and **scalable**, even for extremely wide schemas.

Profiler automatically checks for whitespace issues, castability problems, mixed data types like numeric values stored as varchars because these subtle inconsistencies commonly appear in CRM, API, and legacy datasets and can silently break joins, filters, and aggregations. By detecting them upfront, the package helps ensure stable transformations, predictable analytics, and safer column-type cleanup.

---

# 🚀 **How to Use This Package**

Profiler introduces a new materialization: **profiling**

This materialization collects all profiling configuration from `config(...)` and automatically executes the full profiling pipeline.

**Important!** Profiler works only in the database where the profiling table located due to system views usage. Make sure you connect to the proper **dbt profile target** with the correctly configured database.

The other way is to run a macros directly.

---

# 📌 Step-by-step usage

## **1. Install the package**

Add to your `packages.yml`:

```sql
packages:
- git: "https://github.com/KaterynaD/Profiler"

```

Run:

```sql
dbt deps
```

---


## **2. Profile a single table**

Create a model with this minimal configuration in an sql file:
```sql
{{ config(
    materialized="profiling",
    table_name="fact_orders"
) }}
```
No SQL is needed!

Fact_Order table expected to be located in the current target database and schema. The output table with the profile will be named as you named yourvmodel and created 
in the current target database and schema. 

More parameters:

```sql
{{ config(
    materialized="profiling",

    database_name="analytics",
    schema_name="public",
    table_name="fact_orders",

    profile_name="orders_profile_2025",

    
    exclude_columns=["debug_flag"],

    num_outliers_columns=["all"],
    num_distribution_columns=["all"],
    vc_top3_columns=["auto"],

    where_clause="order_date >= '2025-01-01'"
) }}
```

## **3. Profile SQL directly**

```sql
{{ config(
    materialized="profiling"
) }}

select * from {{ source('fivetran_salesforce', 'account') }}

```

table_name or SQL_to_Profile are the only mandatory parameters.

More parameters:

```sql
{{ config(
    materialized="profiling",
    profile_name="active_users_jan",
    num_outliers_columns=["all"],
    vc_top3_columns=["all"]
) }}

select *
from {{ ref("user_events")}} 
where event_date >= '2025-01-01'
  and event_date < '2025-02-01'
```

---

## **4. Profile multiple tables**

```sql
{{ config(materialized='profiling',
        dist='all',
        profile_name='current_FY_profile',
        schema_name='fivetran_salesforce_quickstart',
        profile_tables = [
        dict(        
        table_name='opportunity' 
            ),
        dict(
        table_name='account' 
            ),   
        dict(
        table_name='opportunity_line_item' 
            ),        
        dict(
        table_name='case' 
            ),     
        dict(
        table_name='training_session_c' 
            ),                                            
        ],
        where_clause="created_date between '2025-07-01' and '2026-06-30'",
        num_outliers_columns=['auto'],
        num_distribution_columns=['auto'],
        vc_top3_columns=['auto'],
        loaddate=var('loaddate')
) }}
```
Parameters can be configured inside the list, specific table dictionary or for all tables in the list outside.

---

## **5. Profile lasrge table with millions of rows**

```sql

{{ config(materialized='profiling',
        dist='all',
        schema_name='dbo',
        exclude_stats_numeric=['placeholder','min','max','avg','stddev_pop','cnt_neg','cnt_zero','cnt_pos','cnt_int'],
        exclude_stats_varchar=['placeholder','min_length','max_length','avg_length','cnt_leading_ws','cnt_trailing_ws','cnt_empty_after_trim','cnt_lower','cnt_upper','cnt_mixed','cnt_cast_int','cnt_cast_decimal','cnt_cast_date','cnt_cast_timestamp'],
        exclude_stats_datetime=['placeholder','min','max'],
        profile_tables = [
        dict(
        profile_name='2025/2026 SY',
        table_name='fact_assignment_completion' ,
        where_clause="score_datetime BETWEEN '2025-07-01' AND '2026-06-30'",
            ),                     
        dict(
        profile_name='2024/2025 SY',
        table_name='fact_assignment_completion' ,
        where_clause="score_datetime BETWEEN '2024-07-01' AND '2025-06-30'",
            ),              
        ],
        max_columns_per_batch=30,
        loaddate=var('loaddate')
) }}

```

loaddate is a dbt variable declared in dbt_project.yml
---
## **6. Use macros for profiling**

```sql
dbt run-operation  create_profile --args "{'database_name':'dev', 'schema_name':'kdrogaieva','table_name':'sample2', 'profiles_db':'dev', 'profiles_schema':'kdrogaieva', 'profiles_table':'profile_from_macros', 'profile_name':'sample2_profile','include_columns':['num_longtail'], 'include_stats_numeric':['min']}"

```
---

## **7. Compare two profiles**

```sql
version: 2

models:
  - name: sfdc_profiles
    data_tests:
      - comparing_profiles_test:
          profile_name_base: 'full_profile'
          profile_name_compared: 'current_FY_profile'
          metrics:
            - name: pct_nulls
              threshold: 10
            - name: pct_uniqs
              threshold: 10
            - name: vc_normalized_shannon_entropy
              threshold: 10              
            - name: num_mean
              threshold: 10
          config:
            severity: warn
            store_failures: true
            alias: full_to_current_FY_comparing
```
Each row in full_to_current_FY_comparing table is column and metric with the mismatch. The results can be selected and analyzed.

## **8. Arguments**


## 🔹 Core Table Parameters

| Parameter | Description |
|----------|-------------|
| **table_name** | Source table name (ignored when `SQL_to_Profile` is used). |
| **database_name** | Optional; defaults to `target.database`. |
| **schema_name** | Optional; defaults to `target.schema`. |
| **profile_name** | Optional custom profile identifier; otherwise auto-generated as:<br>`<db>_<schema>_<table>[_where_...] [_limit_...]` |
| **profiles_db** | Database storing the profiles table (default: `target.database`). |
| **profiles_schema** | Schema storing the profiles table (default: `target.schema`). |
| **profiles_table** | Table name for profile results (default: `'profiles'` if created by macros, or the model name when using the Profiling materialization). |

---

## 🔹 Column Inclusion/Exclusion Parameters

| Parameter | Description |
|----------|-------------|
| **include_columns** | Only profile these columns (others excluded). |
| **exclude_columns** | Skip these columns. |
| **num_outliers_columns** | Numeric columns for outlier profiling. Empty → no outlier detection. Other valid values: `['all']` or `['auto']` to process all numeric columns. |
| **num_distribution_columns** | Numeric columns for histogram/percentile distributions. Empty → no distributions. Other valid values: `['all']` or `['auto']`. |
| **vc_top3_columns** | Varchar columns for Top-3 + entropy analysis. Empty → no Top-3. Other valid values: `['all']` for all varchar columns, or `['auto']` to process columns whose distinct values ≥ `auto_for_top3_num_unq_val`. |

---

## 🔹 Statistic Configuration

| Parameter | Description |
|----------|-------------|
| **include_stats_numeric** | Stats to compute for numeric columns.<br>**Default:**<br>`placeholder, min, max, avg, stddev_pop, cnt_neg, cnt_zero, cnt_pos, cnt_int` |
| **include_stats_varchar** | Stats for varchar columns.<br>**Default:**<br>`placeholder, min_length, max_length, avg_length, cnt_leading_ws, cnt_trailing_ws, cnt_empty_after_trim, cnt_lower, cnt_upper, cnt_mixed, cnt_cast_int, cnt_cast_decimal, cnt_cast_date, cnt_cast_timestamp` |
| **include_stats_datetime** | Stats for datetime columns.<br>**Default:** `placeholder, min, max` |
| **exclude_stats_*** | Stats to skip (removed from include lists). |

---

## 🔹 Placeholders

| Parameter | Description |
|----------|-------------|
| **placeholders** | Dict defining placeholder values.<br>**Default:** `dict(numeric=0, text='Unknown', date='1900-01-01')` |

---

## 🔹 Data Selection

| Parameter | Description |
|----------|-------------|
| **where_clause** | Optional SQL filter for source data. |
| **row_limit** | Optional `LIMIT` for sampling (e.g., for large tables). |

---

## 🔹 Batching

| Parameter | Description |
|----------|-------------|
| **max_columns_per_batch** | Max number of columns processed per batch (default **20**). |

---

## 🔹 Top-3 Value Behavior

| Parameter | Description |
|----------|-------------|
| **auto_for_top3_num_unq_val** | Skip Top-3/entropy if column distinct count exceeds this threshold.<br>**Default:** `20` |

---

## 🔹 SQL-to-Profile Mode

| Parameter | Description |
|----------|-------------|
| **SQL_to_Profile** | Raw SQL query to profile instead of a table. |

---

## 🔹 Other Parameters

| Parameter | Description |
|----------|-------------|
| **loaddate** | Optional timestamp stored in profiling table.<br>**Default:** `current_timestamp` |
---


# 📊 **Profiling Output**

The profiling table contains metrics for:

| Column                          | Data Type                      | Comment |
|---------------------------------|---------------------------------|---------|
| profile_column_id               | VARCHAR(32)                     | Unique ID of the profiled column within the profiling framework. |
| profile_name                    | VARCHAR(5000)                   | Name of the profile run (e.g., CurrentFY, Full). |
| profile_limited_to_where_clause | VARCHAR(4000)                   | Optional WHERE clause applied during profiling to limit rows. |
| profile_limited_to_rows         | INTEGER                         | Optional row limit applied to the profiling query. |
| database_name                   | VARCHAR(128)                    | Source database name of the column. |
| schema_name                     | VARCHAR(128)                    | Source schema name of the column. |
| table_name                      | VARCHAR(128)                    | Source table name of the column. |
| column_name                     | VARCHAR(128)                    | Column name being profiled. |
| ordinal_position                | INTEGER                         | Column position within the table. |
| data_type                       | VARCHAR(128)                    | Original Redshift data type. |
| length_or_precision             | VARCHAR(25)                     | Length, precision, or scale information extracted from metadata. |
| is_nullable                     | VARCHAR(128)                    | Whether the column allows NULLs. |
| column_default                  | VARCHAR(4000)                   | Default value defined for the column, if any. |
| data_type_category              | VARCHAR(10)                     | Normalized category (numeric, varchar, date). |
| total_rows                      | INTEGER                         | Total number of rows analyzed. |
| cnt_nulls                       | INTEGER                         | Number of NULL values. |
| pct_nulls                       | NUMERIC(38,10)                  | Percentage of NULLs. |
| cnt_uniqs                       | INTEGER                         | Number of distinct values. |
| pct_uniqs                       | NUMERIC(38,10)                  | Percent of unique values (distinct/total). |
| num_cnt_placeholders            | INTEGER                         | Number of placeholder numeric values (e.g., -1, 0). |
| num_pct_placeholders            | NUMERIC(38,10)                  | Percentage of numeric placeholder values. |
| num_min                         | NUMERIC(38,10)                  | Minimum numeric value. |
| num_max                         | NUMERIC(38,10)                  | Maximum numeric value. |
| num_mean                        | NUMERIC(38,10)                  | Mean (average) of numeric values. |
| num_sd_pop                      | NUMERIC(38,10)                  | Population standard deviation. |
| num_cnt_neg                     | INTEGER                         | Count of negative numeric values. |
| num_pct_neg                     | NUMERIC(38,10)                  | Percent negative values. |
| num_cnt_zero                    | INTEGER                         | Count of zeros. |
| num_pct_zero                    | NUMERIC(38,10)                  | Percentage zeros. |
| num_cnt_pos                     | INTEGER                         | Count of positive values. |
| num_pct_pos                     | NUMERIC(38,10)                  | Percent positive values. |
| num_cnt_int                     | INTEGER                         | Count of values that are mathematically integers. |
| num_pct_int                     | NUMERIC(38,10)                  | Percentage of numeric values that are integers. |
| num_sd_samp                     | NUMERIC(38,10)                  | Sample standard deviation. |
| num_q1                          | NUMERIC(38,10)                  | First quartile (25th percentile). |
| num_q3                          | NUMERIC(38,10)                  | Third quartile (75th percentile). |
| skewness                        | NUMERIC(38,10)                  | Measure of distribution asymmetry. |
| excess_kurtosis                 | NUMERIC(38,10)                  | Measure of tailedness relative to a normal distribution. |
| outlier_method                  | VARCHAR(10)                     | Method used for outlier detection (sigma, Tukey). |
| outlier_lo                      | NUMERIC(38,10)                  | Lower outlier threshold. |
| outlier_hi                      | NUMERIC(38,10)                  | Upper outlier threshold. |
| num_cnt_outlier                 | INTEGER                         | Count of outlier values. |
| num_pct_outlier                 | NUMERIC(38,10)                  | Percentage outliers. |
| num_histogram                  | SUPER                           | Numeric histogram as SUPER (JSON-like) structure ({"Bin1":83.66,"Bin2":0.00,"Bin3":0.00,"Bin4":0.00,"Bin5":0.00,"Bin6":10.43,"Bin7":0.00,"Bin8":0.00,"Bin9":0.00,"Bin10":5.90}). |
| vc_cnt_placeholders             | INTEGER                         | Count of placeholder text values (Unknown, N/A, etc.). |
| vc_pct_placeholders             | NUMERIC(38,10)                  | Percentage placeholder text values. |
| vc_min_length                   | INTEGER                         | Minimum string length. |
| vc_max_length                   | INTEGER                         | Maximum string length. |
| vc_avg_length                   | INTEGER                         | Average string length. |
| vc_cnt_leading_ws               | INTEGER                         | Count of values with leading whitespace. |
| vc_pct_leading_ws               | NUMERIC(38,10)                  | Percentage with leading whitespace. |
| vc_cnt_trailing_ws              | INTEGER                         | Count of values with trailing whitespace. |
| vc_pct_trailing_ws             | NUMERIC(38,10)                  | Percentage with trailing whitespace. |
| vc_cnt_empty_after_trim         | INTEGER                         | Count of values that become empty after trimming whitespace. |
| vc_pct_empty_after_trim         | NUMERIC(25,2)                   | Percentage of trimmed-empty values. |
| vc_cnt_lower                    | INTEGER                         | Count of all-lowercase strings. |
| vc_pct_lower                    | NUMERIC(38,10)                  | Percentage lowercase. |
| vc_cnt_upper                    | INTEGER                         | Count of all-uppercase strings. |
| vc_pct_upper                    | NUMERIC(38,10)                  | Percentage uppercase. |
| vc_cnt_mixed                    | INTEGER                         | Count of mixed-case strings. |
| vc_pct_mixed                    | NUMERIC(38,10)                  | Percentage mixed-case. |
| vc_cnt_cast_int                 | INTEGER                         | Count of values castable to integer. |
| vc_pct_cast_int                 | NUMERIC(38,10)                  | Percent castable to integer. |
| vc_cnt_cast_decimal             | INTEGER                         | Number of values castable to decimal. |
| vc_pct_cast_decimal             | NUMERIC(38,10)                  | Percent castable to decimal. |
| vc_cnt_cast_date                | INTEGER                         | Count of values castable to DATE. |
| vc_pct_cast_date                | NUMERIC(38,10)                  | Percent castable to DATE. |
| vc_cnt_cast_ts                  | INTEGER                         | Count castable to TIMESTAMP. |
| vc_pct_cast_ts                  | NUMERIC(38,10)                  | Percent castable to TIMESTAMP. |
| vc_top3_pct                     | SUPER                           | Top 3 most frequent text values with percentages. as SUPER (JSON-like) structure  ({"NULL":59.91,"District Coordinator":32.62,"School Coordinator":7.46,"Other_":0})|
| vc_shannon_entropy              | NUMERIC(38,10)                  | Shannon entropy (measure of unpredictability). |
| vc_normalized_shannon_entropy   | NUMERIC(38,10)                  | Normalized entropy (0–1). |
| dt_cnt_placeholders             | INTEGER                         | Count of placeholder dates (1900-01-01, 9999-12-31). |
| dt_pct_placeholders             | NUMERIC(38,10)                  | Percentage placeholder dates. |
| dt_min                          | VARCHAR(20)                     | Minimum date value. |
| dt_max                          | VARCHAR(20)                     | Maximum date value. |
| remarks                         | VARCHAR(256)                    | Column`s comment in the database |
| loaddate                        | TIMESTAMP WITHOUT TIME ZONE     | Timestamp when the profile row was inserted. |


---

# 🔧 Architecture

The Profiler package is organized by macro file.  
Each file groups together the related macros that power a specific part of the profiling pipeline.

```
macros/
  ├── create_profile.sql
  ├── profiling_core.sql
  ├── profiling_outliers.sql
  ├── profiling_distribution.sql
  ├── profiling_top3_shannon_entropy.sql
  ├── profiling_utils.sql
  ├── create_table_for_profile.sql
  ├── profiling_materialization.sql
  └── comparing_profiles_test.sql
```

## File-by-file Overview

---

### 📄 profiling.sql
**Macros:**
- `create_profile` — orchestrates the entire profiling workflow  
  (temp table creation, batching, core stats, outliers, distributions, Top-3 entropy, cleanup).

---

### 📄 profiling_core.sql
**Macros:**
- `profiling_columns_core` — computes core profiling metrics for all columns  
  (nulls, uniques, min/max, averages, datatype-specific stats, placeholders).

---

### 📄 profiling_outliers.sql
**Macros:**
- `profiling_outliers` — computes numeric distribution shape metrics  
  (Q1, Q3, IQR, skewness, kurtosis), selects Tukey IQR vs 3-Sigma method,  
  calculates outlier counts, and updates profiling table rows.

---

### 📄 profiling_distribution.sql
**Macros:**
- `profiling_distribution` — generates 10-bin numeric histograms using the 5th–95th percentile range,  
  assigns values to bins, and stores the result as a SUPER JSON object.

---

### 📄 profiling_top3_shannon_entropy.sql
**Macros:**
- `profiling_top3_shannon_entropy` — computes Top-3 value distribution,  
  “Other_” bucket percentage, Shannon entropy, and normalized entropy for varchar columns.

---

### 📄 profiling_utils.sql
**Macros:**
- `sql_in_list_str` — converts a list into SQL IN-list format.  
- `get_columns_categories` — returns (column_name, data_type_category).  
- `create_temp_table` — materializes a temporary table from a physical table.  
- `create_temp_table_from_SQL` — temp table from arbitrary SQL.  
- `drop_temp_table` — drops a temp table.  
- `delete_profile` — removes prior profile rows for same profile_name.  
- `clean_up_profiling_table` — removes bootstrap rows with NULL profile_name.

---

### 📄 create_table_for_profile.sql
**Macros:**
- `create_table_for_profile` — creates the profiling results table with full schema  
  (core stats, outliers, distributions, Top-3/entropy, metadata), DISTSTYLE ALL, PK on profile_column_id; used in profiling from macros
- `profiling_table_template` — an empty SELECT with NULL-casted columns matching the exact schema;  
  used in materialization

---

### 📄 profiling_materialization.sql
**Materialization:**
- `profiling` — dbt materialization that runs the entire profiling process on:
  - a single table  
  - multiple tables (`profile_tables`)  
  - or a SQL model (`SQL_to_Profile`)  
  Handles bootstrap creation, cleanup, grants, docs, and transaction boundaries.

---

### 📄 comparing_profiles_test.sql
**Tests:**
- `comparing_profiles_test` — compares two profile snapshots across selected metrics,  
  computing absolute or relative differences and returning failing rows.

---

### 📄 Documentation
- All macro documentation is centrally defined in:  
  **`schema_profiling.yml`**

---
