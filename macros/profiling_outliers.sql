{#-
  Macro: profiling_outliers

  Purpose:
    Compute outlier statistics for selected numeric columns from a temporary
    profiling table and update the corresponding rows in the profiles table.

    For each configured column it:
      • Validates that the column is categorized as numeric
      • Computes:
          – sample standard deviation (STDDEV_SAMP)
          – Q1 and Q3 (25th / 75th percentiles)
          – skewness and excess kurtosis (shape of distribution)
          – both 3-sigma and Tukey IQR “fences”
      • Automatically chooses the outlier detection method:
          – 'sigma3' for near-normal, sufficiently large samples
          – 'tukey_iqr' otherwise (skewed or small-N data)
      • Counts values outside the chosen fences
      • Updates the profiles table with:
          – num_sd_samp, num_q1, num_q3
          – skewness, excess_kurtosis
          – outlier_method, outlier_lo, outlier_hi
          – num_cnt_outlier, num_pct_outlier

  Arguments:
    num_outliers_columns (list[str]):
      Controls which columns get outlier profiling:
        • [] (empty) → no outlier profiling is performed
        • ['all'] or ['auto'] → all columns in columns_categories
          whose data_type_category = 'numeric'
        • Any other list → only those named columns are considered;
          each still must be categorized as 'numeric' to be processed.

    columns_categories (list[tuple]):
      List of (column_name, data_type_category) tuples for all columns
      in the temp table (typically from Profiler.get_columns_categories).
      Used to:
        • Derive the “all/auto” numeric column set
        • Validate that requested columns are numeric.

    temp_table_name (str):
      Name of the temporary table that holds the profiled dataset.
      This table is assumed to already reflect any WHERE / LIMIT applied
      upstream (create_profile, create_temp_table, etc.).

    profiles_db (str):
      Database/catalog where the profiles table resides.

    profiles_schema (str):
      Schema of the profiles table.

    profiles_table (str):
      Name of the profiles table to update.

    schema_name (str):
      Schema name of the *original* table / logical source being profiled.
      Used in the UPDATE filter.

    table_name (str):
      Name of the *original* table / logical source being profiled.
      Used in the UPDATE filter.

    profile_name (str):
      Logical name of this profile run. Used in the UPDATE filter.

  Behavior details:
    • Column selection:
        – If num_outliers_columns is ['all'] or ['auto'], it builds
          outlier_columns from all entries in columns_categories
          where data_type_category = 'numeric'.
        – Otherwise, it uses the provided list as-is, and for each
          column it checks that the category is 'numeric'; non-numeric
          or missing columns are logged and skipped.

    • Outlier computation (per column):
        1) data CTE:
             – SELECT <col> AS value
             – WHERE value IS NOT NULL
        2) moments CTE:
             – n (COUNT), mean_v (AVG), sd_v (STDDEV_SAMP)
        3) percentiles CTE:
             – q1, q3 via PERCENTILE_CONT
        4) shape CTE:
             – skewness and excess_kurtosis based on standardized values
               (0 when sd_v = 0)
        5) fences CTE:
             – iqr = q3 - q1
             – sigma3_lo / sigma3_hi = mean_v ± 3 * sd_v
             – tukey_lo / tukey_hi  = q1 -/+ 1.5 * IQR
        6) config CTE:
             – Chooses recommendation:
                 · 'sigma3' if:
                     n >= 100
                     sd_v > 0
                     ABS(skewness) <= 0.5
                     excess_kurtosis BETWEEN -0.5 AND 0.5
                 · 'tukey_iqr' otherwise
             – Carries skewness, excess_kurtosis, fences, and n
        7) Final SELECT:
             – Picks outlier_lo/outlier_hi from Tukey vs 3-sigma
             – num_cnt_outlier = count(values ≤ lo OR ≥ hi)
             – num_pct_outlier = 100 * cnt / n, rounded to 2 decimals,
               returned as DECIMAL(38,10).

    • Profiles table update:
        – Reads the first row from the outlier query
        – Updates the row in profiles_db.profiles_schema.profiles_table
          where:
             database_name = target.database
             schema_name   = <schema_name arg>
             table_name    = <table_name arg>
             profile_name  = <profile_name arg>
             column_name   = <current column>
        – Writes:
             num_sd_samp, num_q1, num_q3,
             skewness, excess_kurtosis,
             outlier_method, outlier_lo, outlier_hi,
             num_cnt_outlier, num_pct_outlier
          using NULL when the corresponding value is missing.

    • Logging:
        – Logs which mode is used ('all/auto' vs explicit list)
        – Logs each processed column and any skipped columns
        – Logs completion per column.
-#}

{% macro profiling_outliers(
    num_outliers_columns,
    columns_categories,
    temp_table_name,
    profiles_db,
    profiles_schema,
    profiles_table,
    schema_name,
    table_name,
    profile_name
) %}


{% set ns_list = namespace(outlier_columns = []) %}

  {% if num_outliers_columns  | length > 0 %}

   {% if num_outliers_columns[0] | lower == 'all' or  num_outliers_columns[0] | lower == 'auto' %}
     
  

    {{ log('10.1 Profiling outliers in all numeric columns', info=True) }}

    {% for col_cat in columns_categories %}
      {% if col_cat[1] == 'numeric' %}
        {% set ns_list.outlier_columns = ns_list.outlier_columns + [col_cat[0]] %}
      {% endif %}
    {% endfor %}


  {% else %}

   {{ log('10.1 Profiling outliers for list of provided columns if they are numeric: ' ~ num_outliers_columns, info=True) }}

   {% set ns_list.outlier_columns = num_outliers_columns %}


   {% endif %}
  {% endif %}








  {# Iterate over configured columns; skip if not categorized as numeric #}
  {% for col in ns_list.outlier_columns %}
    {{ log('Outliers: processing column ' ~ col, info=True) }}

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



    {# Build outlier metrics over non-null values for the column #}
    {% set outliers %}
      WITH data AS (
        SELECT {{ col }} AS value
        FROM {{ temp_table_name }}
        WHERE {{ col }} IS NOT NULL
      ),
      moments AS (
        SELECT
          COUNT(*)        AS n,
          AVG(value)      AS mean_v,
          STDDEV_SAMP(value) AS sd_v
        FROM data
      ),
      percentiles AS (
        SELECT DISTINCT
          PERCENTILE_CONT(0.25) WITHIN GROUP (ORDER BY value) OVER () AS q1,
          PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY value) OVER () AS q3
        FROM data
      ),
      shape AS (
        SELECT
          CASE WHEN m.sd_v > 0
               THEN AVG(POWER((f.value - m.mean_v) / nullif(m.sd_v,0), 3))
               ELSE 0 END AS skewness,
          CASE WHEN m.sd_v > 0
               THEN AVG(POWER((f.value - m.mean_v) / nullif(m.sd_v,0), 4)) - 3
               ELSE 0 END AS excess_kurtosis
        FROM data f
        CROSS JOIN moments m
        GROUP BY m.sd_v
      ),
      fences AS (
        SELECT
          m.n,
          m.mean_v,
          m.sd_v,
          p.q1,
          p.q3,
          (p.q3 - p.q1)              AS iqr,
          (m.mean_v - 3 * m.sd_v)    AS sigma3_lo,
          (m.mean_v + 3 * m.sd_v)    AS sigma3_hi,
          (p.q1 - 1.5 * (p.q3 - p.q1)) AS tukey_lo,
          (p.q3 + 1.5 * (p.q3 - p.q1)) AS tukey_hi
        FROM moments m
        CROSS JOIN percentiles p
      ),
      config AS (
        SELECT
          f.n,
          f.mean_v,
          f.sd_v,
          f.q1,
          f.q3,
          f.iqr,
          f.sigma3_lo,
          f.sigma3_hi,
          f.tukey_lo,
          f.tukey_hi,
          s.skewness,
          s.excess_kurtosis,
          CASE
            WHEN f.n >= 100
             AND f.sd_v > 0
             AND ABS(s.skewness) <= 0.5
             AND s.excess_kurtosis BETWEEN -0.5 AND 0.5
            THEN 'sigma3'
            ELSE 'tukey_iqr'
          END AS recommendation,
          CASE
            WHEN f.n >= 100
             AND f.sd_v > 0
             AND ABS(s.skewness) <= 0.5
             AND s.excess_kurtosis BETWEEN -0.5 AND 0.5
            THEN 'Low skew & near-normal tails → use 3-sigma.'
            ELSE 'Skewed/heavy-tailed or small N → use Tukey IQR.'
          END AS recommendation_reason
        FROM fences f
        CROSS JOIN shape s
      )
      SELECT
        config.n,
        config.sd_v,
        config.q1,
        config.q3,
        config.skewness,
        config.excess_kurtosis,
        config.recommendation AS outlier_method,
        CASE WHEN config.recommendation = 'tukey_iqr' THEN config.tukey_lo ELSE config.sigma3_lo END AS outlier_lo,
        CASE WHEN config.recommendation = 'tukey_iqr' THEN config.tukey_hi ELSE config.sigma3_hi END AS outlier_hi,
        SUM(
          CASE
            WHEN outlier_lo >= data.value THEN 1
            WHEN outlier_hi <= data.value THEN 1
            ELSE 0
          END
        ) AS num_cnt_outlier,
        ROUND(100 * num_cnt_outlier::DECIMAL / nullif(n,0), 2)::DECIMAL(38,10) AS num_pct_outlier
      FROM data
      CROSS JOIN config
      GROUP BY
        config.n,
        config.sd_v,
        config.q1,
        config.q3,
        config.iqr,
        config.sigma3_lo,
        config.sigma3_hi,
        config.tukey_lo,
        config.tukey_hi,
        config.skewness,
        config.excess_kurtosis,
        config.recommendation
    {% endset %}

    {% set cols_tbl = run_query(outliers) %}



    {% if cols_tbl | length == 0 %}
      {{ log('⚠️ No data found for column: ' ~ col, info=True) }}
      {% continue %}
    {% endif %}
    {# Update profiles table with the computed outlier metrics for the column #}





   
    {% set update_profiles_table %}
      UPDATE {{ profiles_db }}.{{ profiles_schema }}.{{ profiles_table }}
      SET
        num_sd_samp      = {% if not cols_tbl.rows[0][1] %} Null {% else %} {{ cols_tbl.rows[0][1] }} {% endif %},
        num_q1           = {% if not cols_tbl.rows[0][2] %} Null {% else %} {{ cols_tbl.rows[0][2] }} {% endif %},
        num_q3           = {% if not cols_tbl.rows[0][3] %} Null {% else %} {{ cols_tbl.rows[0][3] }} {% endif %},
        skewness         = {% if not cols_tbl.rows[0][4] %} Null {% else %} {{ cols_tbl.rows[0][4] }} {% endif %},
        excess_kurtosis  = {% if not cols_tbl.rows[0][5] %} Null {% else %} {{ cols_tbl.rows[0][5] }} {% endif %},
        outlier_method   = '{{ cols_tbl.rows[0][6] }}',
        outlier_lo       = {% if not cols_tbl.rows[0][7] %} Null {% else %} {{ cols_tbl.rows[0][7] }} {% endif %},
        outlier_hi       = {% if not cols_tbl.rows[0][8] %} Null {% else %} {{ cols_tbl.rows[0][8] }} {% endif %},
        num_cnt_outlier  = {% if not cols_tbl.rows[0][9] %} Null {% else %} {{ cols_tbl.rows[0][9] }} {% endif %},
        num_pct_outlier  = {% if not cols_tbl.rows[0][10] %} Null {% else %} {{ cols_tbl.rows[0][10] }} {% endif %}
      WHERE database_name = '{{ target.database }}'
        AND schema_name   = '{{ schema_name }}'
        AND table_name    = '{{ table_name }}'
        AND profile_name  = '{{ profile_name }}'
        AND column_name   = '{{ col }}';
    {% endset %}

    {{ run_query(update_profiles_table) }}
    {{ log('Outliers: finished ' ~ col, info=True) }}

  {% endfor %}
a
{% endmacro %}
