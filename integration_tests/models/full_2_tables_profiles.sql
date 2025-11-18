{{ config(materialized='profiling',
        dist='all',
        profile_name='full_profile',
        profile_tables = [
        dict(        
        table_name='sample1' 
            ),
        dict(
        table_name='sample2' 
            ),                                          
        ],
        num_outliers_columns=['all'],
        num_distribution_columns=['all'],
        vc_top3_columns=['all']
) }}

