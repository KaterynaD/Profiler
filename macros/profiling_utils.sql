{#-
  Macro: sql_in_list_str

  Purpose:
    Build a single-quoted, comma-separated string suitable for an IN (...) list.
    Each value is:
      • cast to string
      • single quotes escaped
      • lowercased

  Arguments:
    values (list):
      List/iterable of values.

  Returns:
    str:
      A string like: 'a', 'b', 'c'
-#}
{% macro sql_in_list_str(values) %}
  {%- set out = [] -%}
  {%- for v in values | list -%}
    {%- set v_escaped = (v | string) | replace("'", "''") | lower -%}
    {%- do out.append("'" ~ v_escaped ~ "'") -%}
  {%- endfor -%}
  {{ return(out | join(', ')) }}
{% endmacro %}

{# ===================================================================================== #}

{#-
  Macro: get_columns_categories

  Purpose:
    Return table columns with a simplified data-type category used by the profiler.
    Categories:
      • 'numeric' for numeric-like types
      • 'varchar' for character/text types
      • 'date'   for date/time/timestamp types
      • 'other'  for everything else (and excluded SUPER)

  Arguments:
    database_name (str):
      database name of the source table.
    schema_name (str):
      Schema name of the source table.
    table_name (str):
      Table name of the source table.
    include_columns (list[str], optional):
      If non-empty, only these columns (case-insensitive) are included.
    exclude_columns (list[str], optional):
      Columns to exclude (case-insensitive). Applied after include filter.

  Returns:
    agate.Table:
      Result set with rows of:
        (column_name, data_type_category)
-#}
{% macro get_columns_categories(database_name,
                                schema_name,
                                table_name,
                                include_columns=[],
                                exclude_columns=[]) %}

  {% set cols_sql %}
    SELECT
      column_name,
      CASE
        /* -------- numeric -------- */
        WHEN LOWER(data_type) IN ('smallint','integer','int','bigint','decimal','numeric','real','double precision') THEN 'numeric'
        WHEN LOWER(data_type) LIKE 'float%%'                                                                     THEN 'numeric'  -- float, float4, float8
        WHEN LOWER(data_type) = 'number'                                                                         THEN 'numeric'

        /* -------- varchar / character -------- */
        WHEN LOWER(data_type) IN ('character varying','varchar','character','char','bpchar','text')              THEN 'varchar'

        /* -------- date / time family -------- */
        WHEN LOWER(data_type) = 'date'                                                                           THEN 'date'
        WHEN LOWER(data_type) LIKE 'timestamp%%'                                                                 THEN 'date'    -- timestamp, timestamptz
        WHEN LOWER(data_type) IN ('time','timetz')                                                               THEN 'date'

        /* -------- everything else -------- */
        ELSE 'other'
      END AS data_type_category
    FROM svv_columns
    WHERE table_catalog='{{ database_name | lower}}'
      AND table_schema = '{{ schema_name | lower }}'
      AND table_name   = '{{ table_name | lower }}'
      AND data_type <> 'super'  -- SUPER can't be COUNT(DISTINCT)

      {% if include_columns | length > 0 %}
        AND LOWER(column_name) IN ({{ sql_in_list_str(include_columns) }})
      {% endif %}

      {% if exclude_columns | length > 0 %}
        AND LOWER(column_name) NOT IN ({{ sql_in_list_str(exclude_columns) }})
      {% endif %}

    ORDER BY ordinal_position;
  {% endset %}

  {% set cols_tbl = run_query(cols_sql) %}

  {{ return(cols_tbl) }}

{% endmacro %}

{# ===================================================================================== #}

{#-
  Macro: create_temp_table

  Purpose:
    Materialize a temporary table with a selected subset of columns from a source
    table, applying an optional WHERE clause and optional LIMIT for sampling.
    This is the standard entry point for table-based profiling.

  Arguments:
    temp_table_name (str):
      Name of the temporary table to create.
    columns (list[tuple]):
      List of (column_name, data_type_category) tuples.
      Only the first element (column_name) is used in the SELECT.
    database_name (str):
      Database of the source table.
    schema_name (str):
      Schema of the source table.
    table_name (str):
      Name of the source table.
    where_clause (str, optional):
      Raw boolean expression without the keyword WHERE; if provided, wrapped as:
        WHERE ( <where_clause> )
    row_limit (int, optional):
      If provided, appends:
        LIMIT <row_limit>

  Behavior:
    • SET SEED TO 42 for deterministic random behavior (if used downstream)
    • DROP TABLE IF EXISTS temp_table_name
    • CREATE TEMPORARY TABLE temp_table_name AS SELECT ...
-#}
{% macro create_temp_table(temp_table_name,
                           columns,
                           database_name,
                           schema_name,
                           table_name,
                           where_clause=None,
                           row_limit=None) %}

  {% set create_temp_table %}
    SET SEED TO 42;
    DROP TABLE IF EXISTS {{ temp_table_name }};
    CREATE TEMPORARY TABLE {{ temp_table_name }} AS
    SELECT
      {% for c in columns %}
        {% if not loop.first %}, {% endif %}
        {{ c[0] }}
      {% endfor %}
    FROM {{ database_name }}.{{ schema_name }}.{{ table_name }}
    {%- if where_clause %}
      WHERE ({{ where_clause }})
    {%- endif %}
    {%- if row_limit %}
      LIMIT {{ row_limit }}
    {%- endif %}
  {% endset %}

  {{ run_query(create_temp_table) }}
{% endmacro %}

{# ===================================================================================== #}

{#-
  Macro: create_temp_table_from_SQL

  Purpose:
    Materialize a temporary table from an arbitrary SQL query to be profiled.
    This enables profiling of derived data sets (not just physical tables).

  Arguments:
    temp_table_name (str):
      Name of the temporary table to create.
    SQL_to_Profile (str):
      The SQL query to execute. It is embedded directly as:
        CREATE TEMPORARY TABLE <temp_table_name> AS
        <SQL_to_Profile>

  Returns:
    str:
      The schema_name in which the temporary table resides, obtained from SVV_ALL_TABLES.

  Behavior:
    • SET SEED TO 42
    • DROP TABLE IF EXISTS temp_table_name
    • CREATE TEMPORARY TABLE temp_table_name AS <SQL_to_Profile>
    • Query SVV_ALL_TABLES for the temp table's schema_name and return it
-#}
{% macro create_temp_table_from_SQL(temp_table_name,
                                    SQL_to_Profile) %}

  {% set create_temp_table %}
    SET SEED TO 42;
    DROP TABLE IF EXISTS {{ temp_table_name }};
    CREATE TEMPORARY TABLE {{ temp_table_name }} AS
    {{ SQL_to_Profile }}
  {% endset %}
  
  {{ run_query(create_temp_table) }}

  {% set get_schema_name %}

    SELECT schema_name
    FROM SVV_ALL_TABLES
    WHERE table_name = '{{ temp_table_name }}';

  {% endset %}


  {% set schema_name = run_query(get_schema_name).columns[0][0] %}
  {{ return(schema_name) }}

{% endmacro %}

{# ===================================================================================== #}

{#-
  Macro: drop_temp_table

  Purpose:
    Drop a temporary (or regular) table if it exists.

  Arguments:
    temp_table_name (str):
      Name of the table to drop.
-#}
{% macro drop_temp_table(temp_table_name) %}
  {% set drop_temp_table %}
    DROP TABLE IF EXISTS {{ temp_table_name }};
  {% endset %}
  {{ run_query(drop_temp_table) }}
{% endmacro %}

{# ===================================================================================== #}

{#-
  Macro: delete_profile

  Purpose:
    Delete existing profiling rows for a specific combination of:
      (database_name, schema_name, table_name, profile_name).

    This is typically used before re-running profiling for the same profile_name
    to avoid duplicating rows.

  Arguments:
    profiles_db (str):
      Database where the profiles table resides.
    profiles_schema (str):
      Schema of the profiles table.
    profiles_table (str):
      Name of the profiles table.
    database_name (str):
      Source database_name associated with the profile rows.
    schema_name (str):
      Source schema_name associated with the profile rows.
    table_name (str):
      Source table_name associated with the profile rows.
    profile_name (str):
      Logical profile identifier to remove.
-#}
{% macro delete_profile(profiles_db, profiles_schema, profiles_table, database_name, schema_name, table_name, profile_name) %}

  {% set delete_profile_sql %}
    DELETE FROM {{ profiles_db }}.{{ profiles_schema }}.{{ profiles_table }}
    WHERE database_name = '{{ database_name | lower}}'
      AND schema_name   = '{{ schema_name | lower}}'
      AND table_name    = '{{ table_name | lower}}'
      AND profile_name  = '{{ profile_name }}';
  {% endset %}

  {{ run_query(delete_profile_sql) }}
{% endmacro %}
{# ===================================================================================== #}

{#-
  Macro: clean_up_profiling_table

  Purpose:
    Remove placeholder / bootstrap rows from the profiles table where profile_name IS NULL.
    This is used in the materialization flow where an “empty” row may be inserted
    just to create the table structure, and needs to be cleaned up afterward.

  Arguments:
    profiles_db (str):
      Database where the profiles table resides.
    profiles_schema (str):
      Schema of the profiles table.
    profiles_table (str):
      Name of the profiles table.
-#}
{% macro clean_up_profiling_table(profiles_db, profiles_schema, profiles_table) %}
  {% set drop_temp_table %}
    DELETE FROM {{ profiles_db }}.{{ profiles_schema }}.{{ profiles_table }} WHERE profile_name IS NULL;
  {% endset %}
  {{ run_query(drop_temp_table) }}
{% endmacro %}