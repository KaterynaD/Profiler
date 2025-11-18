{{ config(materialized='profiling',
        dist='all',
        profile_name='full_profile',  
        table_name='sample1' ,
        row_limit=42
) }}

