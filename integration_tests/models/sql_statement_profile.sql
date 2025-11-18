{{ config(materialized='profiling',
        dist='all',
        profile_name='sql_profile',
        num_outliers_columns=['auto'],
        num_distribution_columns=['auto'],
        vc_top3_columns=['auto']
) }}

select * from {{ ref('sample1') }}