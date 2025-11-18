{#-
  Macro: profiling_distribution

  Purpose:
    Compute a 10-bin numeric histogram for selected numeric columns from the
    temporary profiling table and store the result as a SUPER JSON object in
    the profiles table.

    For each configured column it:
      • Validates that the column is categorized as numeric
      • Builds a 10-bin histogram over the 5th–95th percentile range
      • Clips values below the 5th percentile into bin 1 and above the 95th
        percentile into bin 10
      • Expresses each bin as a percentage of non-NULL rows (1–10, 2 decimals)
      • Stores the histogram in num_histogram as a SUPER value:
          {"Bin1": pct, "Bin2": pct, ..., "Bin10": pct}

  Arguments:
    num_distribution_columns (list[str]):
      Controls which columns get histogram profiling:
        • [] (empty)  → no histogram profiling is performed
        • ['all'] or ['auto']
            → all columns in columns_categories where data_type_category = 'numeric'
        • Any other list of column names
            → only those columns are considered; each must be numeric or is skipped.

    columns_categories (list[tuple]):
      List of (column_name, data_type_category) tuples for all columns in the
      temp table (typically from Profiler.get_columns_categories). Used to:
        • Derive the “all/auto” numeric column set
        • Validate explicitly requested columns are numeric.

    temp_table_name (str):
      Name of the temporary table holding the profiled dataset.
      Assumed to already reflect any WHERE / LIMIT applied upstream.

    profiles_db (str):
      Database/catalog where the profiles table resides.

    profiles_schema (str):
      Schema of the profiles table.

    profiles_table (str):
      Name of the profiles table to update.

    schema_name (str):
      Schema name of the original table / logical source being profiled.
      Used in the UPDATE filter.

    table_name (str):
      Name of the original table / logical source being profiled.
      Used in the UPDATE filter.

    profile_name (str):
      Logical name of this profile run. Used in the UPDATE filter.

  Behavior details:
    Column selection:
      • If num_distribution_columns[0] is 'all' or 'auto' (case-insensitive),
        the macro builds dist_columns from all entries in columns_categories
        where data_type_category = 'numeric'.
      • Otherwise, dist_columns is just num_distribution_columns.
      • For each column in dist_columns, the macro double-checks that it exists
        in columns_categories and is numeric; non-numeric or missing columns
        are logged and skipped.

    Histogram computation (per column):
      1) base CTE:
           – SELECT <col> AS num_value
           – WHERE num_value IS NOT NULL
      2) pct CTE:
           – p01 = PERCENTILE_CONT(0.05) over all non-NULL values
           – p99 = PERCENTILE_CONT(0.95) over all non-NULL values
      3) binned CTE:
           – Assigns each value to bin_idx ∈ {1..10}:
               · NULL if p01 or p99 is NULL (no data)
               · 10 if p99 = p01 (all values the same)
               · 10 if num_value ≥ p99 (upper tail)
               · 1  if num_value ≤ p01 (lower tail)
               · Else: scaled into 10 equal-width bins between p01 and p99
      4) counts CTE:
           – Counts rows per bin_idx
      5) gen10 / filled:
           – Ensures all bins 1..10 exist, with zero counts where missing
      6) totals / pct_filled:
           – tot = total count
           – pct = ROUND(100.0 * cnt / tot, 2) per bin
      7) final:
           – Builds a JSON object:
               {"Bin1": pct1, "Bin2": pct2, ..., "Bin10": pct10}
             using LISTAGG + JSON_PARSE, cast to SUPER as histogram.

    Profiles table update:
      • Reads the first row from the histogram query
      • For the matching row in profiles_db.profiles_schema.profiles_table
        where:
           database_name = target.database
           schema_name   = <schema_name arg>
           table_name    = <table_name arg>
           profile_name  = <profile_name arg>
           column_name   = <current column>
        sets:
           num_histogram = SUPER JSON object with "Bin1"–"Bin10" percentages
                          (or NULL if the query returned no histogram)

    Logging:
      • Logs whether it is profiling all numeric columns vs an explicit list
      • Logs each processed column and any skipped columns
      • Logs completion for each column’s distribution profiling.
-#}



{% macro profiling_distribution(
    num_distribution_columns,
    columns_categories,
    temp_table_name,
    profiles_db,
    profiles_schema,
    profiles_table,
    schema_name,
    table_name,
    profile_name
) %}


  
  {% set ns_list = namespace(dist_columns = []) %}

  {% if num_distribution_columns  | length > 0 %}

   {% if num_distribution_columns[0] | lower == 'all' or num_distribution_columns[0] | lower  == 'auto' %}
     
  

    {{ log('10.1 Profiling distribution for all numeric columns', info=True) }}

    {% for col_cat in columns_categories %}
      {% if col_cat[1] == 'numeric' %}
        {% set ns_list.dist_columns = ns_list.dist_columns + [col_cat[0]] %}
      {% endif %}
    {% endfor %}
   

  {% else %}

   {{ log('10.1 Profiling distribution for list of provided columns if they are numeric: ' ~ num_distribution_columns, info=True) }}

   {% set ns_list.dist_columns = num_distribution_columns %}


   {% endif %}
  {% endif %}
  
  {% for col in ns_list.dist_columns %}
    {{ log('Distribution: processing ' ~ col, info=True) }}

    {# Ensure the column exists and is NUMERIC in the provided categories #}
    {% set ns = namespace(found_numeric=false) %}
    {% for col_cat in columns_categories %}
      {% if col_cat[0] == col and col_cat[1] == 'numeric' %}
        {% set ns.found_numeric = true %}
        {% break %}
      {% endif %}
    {% endfor %}

    {% if not ns.found_numeric %}
      {{ log('⚠️ Skipping non-numeric or missing column: ' ~ col, info=True) }}
      {% continue %}
    {% endif %}

    {# Build a single query that calculates
      10-bin histogram for each col using P1–P9 bounds (SUPER JSON)
      and returns:
       - histogram::SUPER
       - column
    #}
    {% set dist %}
WITH base AS (
    SELECT {{ col }} AS num_value
    FROM {{ temp_table_name }}
    WHERE {{ col }} IS NOT NULL
),
pct AS (
    SELECT DISTINCT
        PERCENTILE_CONT(0.05) WITHIN GROUP (ORDER BY num_value) OVER () AS p01,
        PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY num_value) OVER () AS p99
    FROM base
),
binned AS (
    SELECT
        CASE
            WHEN p.p99 IS NULL OR p.p01 IS NULL THEN NULL       -- no data
            WHEN p.p99 = p.p01 THEN 10                          -- all values the same
            WHEN b.num_value >= p.p99 THEN 10                   -- clip upper tail
            WHEN b.num_value <= p.p01 THEN 1                    -- clip lower tail
            ELSE LEAST(
                10,
                GREATEST(
                    1,
                    FLOOR(((b.num_value - p.p01) / NULLIF(p.p99 - p.p01, 0)) * 10) + 1
                )
            )
        END::int AS bin_idx
    FROM base b
    CROSS JOIN pct p
),
counts AS (
    SELECT bin_idx, COUNT(*)::int AS cnt
    FROM binned
    WHERE bin_idx IS NOT NULL
    GROUP BY bin_idx
),
-- Generate 1..10
gen10 AS (
    SELECT 1 AS i UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5
    UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9 UNION ALL SELECT 10
),
filled AS (
    SELECT g.i AS bin_idx, COALESCE(c.cnt, 0)::int AS cnt
    FROM gen10 g
    LEFT JOIN counts c ON c.bin_idx = g.i
),
totals AS (
    SELECT SUM(cnt)::float AS tot
    FROM filled
),
pct_filled AS (
    SELECT
        f.bin_idx,
        ROUND(100.0 * f.cnt / NULLIF(t.tot, 0), 2) AS pct
    FROM filled f
    CROSS JOIN totals t
)
,final as (
SELECT
    JSON_PARSE(
        '{' ||
        LISTAGG(
            '"Bin' || bin_idx::varchar || '": ' ||
            TO_CHAR(pct, 'FM999999990.00'),
            ', '
        ) WITHIN GROUP (ORDER BY bin_idx)
        || '}'
    )::super AS histogram
FROM pct_filled
)
SELECT *
FROM final
WHERE histogram IS NOT NULL;


    {% endset %}

    {% set cols_tbl = run_query(dist) %}



    {% if cols_tbl | length == 0 %}
      {{ log('⚠️ No data found for column: ' ~ col, info=True) }}
      {% continue %}
    {% endif %}

    {# Update profiles table for this column #}
    {% set update_profiles_table %}
      UPDATE {{ profiles_db }}.{{ profiles_schema }}.{{ profiles_table }}
      SET
        num_histogram                    = {% if not cols_tbl.rows[0][0] %} Null {% else %} json_parse(rtrim(ltrim('{{ cols_tbl.rows[0][0] }}'::varchar,'"'),'"')) {% endif %} 
      WHERE database_name = '{{ target.database }}'
        AND schema_name   = '{{ schema_name }}'
        AND table_name    = '{{ table_name }}'
        AND profile_name  = '{{ profile_name }}'
        AND column_name   = '{{ col }}';
    {% endset %}

    {{ run_query(update_profiles_table) }}
    {{ log('Distribution: finished ' ~ col, info=True) }}
  {% endfor %}

{% endmacro %}
