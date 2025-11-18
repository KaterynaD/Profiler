{#-
  Test: comparing_profiles_test

  Purpose:
    Compare two profiling runs (base vs compared) for the same table/columns
    across a list of metrics. Produces a row for each column/metric combination
    where the difference exceeds the configured threshold.

    This test is used to:
      • Detect schema-quality drift between two profile snapshots
      • Compare pct-based metrics (absolute % difference)
      • Compare raw numeric metrics (relative difference)

  Arguments:
    model:
      The profiling table (usually ref('profiles') or a profiling model).
      Both base and compared profile rows are read from this table.

    database_name (str, optional):
      Optional filter restricting both base and compared rows to this database.

    schema_name (str, optional):
      Optional filter restricting to a specific schema.

    table_name (str, optional):
      Optional filter restricting to a specific table.

    profile_name_base (str):
      The profile_name of the baseline profile.

    profile_name_compared (str):
      The profile_name of the profile to compare against.

    metrics (list[dict]):
      A list of metric dictionaries of the form:
         dict(name='<column_name_in_profiles_table>', threshold=<number>)
      Example:
         metrics=[
           dict(name='pct_nulls', threshold=10),
           dict(name='pct_uniqs', threshold=10)
         ]

      Each metric produces its own SELECT block, and all SELECT blocks are
      UNION ALL together.

  Behavior:
    • For each metric dictionary `m`:
         – m.name       → column in the profiling table (e.g., 'pct_nulls')
         – m.threshold  → comparison threshold value

    • Base rows (sfp) and compared rows (sryp) are joined on:
         database_name, schema_name, table_name, column_name

    • Optional filters are applied only to the base side, but since base and
      compared are joined 1-to-1, the entire row pair is restricted.

    • Profile selection:
         sfp.profile_name = profile_name_base
         sryp.profile_name = profile_name_compared

    • Difference logic:
        – For *percentage metrics* (identified by substring "pct" in m.name):
              abs(base_value − compared_value) > threshold

        – For all *other metrics*:
              abs(base_value − compared_value) / NULLIF(base_value, 0) > threshold
          (Relative difference; avoids division by zero.)

    • Output columns:
         base_profile_column_id
         compared_profile_column_id
         base_profile_name
         compared_profile_name
         database_name
         schema_name
         table_name
         column_name
         data_type
         metric_name
         base_value
         compared_value

    • Generates one SELECT per metric and UNION ALLs them together.

  Test failure meaning:
    The test fails if *any* metric for *any* column exceeds its configured threshold.
    Each failing row is returned as a separate test failure record.

-#}


{% test comparing_profiles_test(
model, 
database_name, 
schema_name, 
table_name, 
profile_name_base, 
profile_name_compared, 
metrics=[dict(name='pct_nulls',threshold=10), dict(name='pct_uniqs',threshold=10),]
 ) 
%}




{% for m in metrics %}
select 
sfp.profile_column_id as base_profile_column_id,
sryp.profile_column_id as compared_profile_column_id,
sfp.profile_name as base_profile_name,
sryp.profile_name as compared_profile_name,
sfp.database_name,
sfp.schema_name,
sfp.table_name,
sfp.column_name,
sfp.data_type,
'{{ m.name }}' as metric_name,
sfp.{{ m.name }} base_value,
sryp.{{ m.name }} compared_value
from {{ model }}  sfp 
join {{ model }} sryp
on  sfp.database_name =sryp.database_name
and sfp.schema_name =sryp.schema_name
and sfp.table_name =sryp.table_name
and sfp.column_name =sryp.column_name
where 

{% if database_name %}
sfp.database_name = '{{ database_name | lower }}'
{% else %}
1=1
{% endif %}

{% if schema_name %}
and sfp.schema_name = '{{ schema_name | lower }}'
{% endif %}

{% if table_name %}
and sfp.table_name = '{{ table_name | lower }}'
{% endif %}

and sfp.profile_name = '{{ profile_name_base  }}'
and sryp.profile_name = '{{ profile_name_compared  }}'
and
(


{% if "pct" in m.name %}
  abs(sfp.{{ m.name }} - sryp.{{ m.name }})> {{ m.threshold }}
{% else %}
  abs(sfp.{{ m.name }} - sryp.{{ m.name }})/NULLIF(sfp.{{ m.name }}, 0) > {{ m.threshold }}
{% endif %}

)

{% if not loop.last %} union all {% endif %}
{% endfor %}


  
 
{% endtest %}