# 🧪 Profiler – Integration Tests Project

This project contains integration tests for the **Profiler** dbt package.  
It validates profiling behavior across different scenarios, including table profiling, SQL-to-profile mode, multi-profile runs, column limits, and macro-invoked profiling.

To run these tests, configure your **integration_tests** profile and ensure `generate_schema_name` is set appropriately so dbt saves test artifacts in your intended schema.  
If not set, dbt will automatically create its own default schema.

---

# 📦 Setup

Profiler and all required packages are included in `packages.yml`.  
Adjust source name to <you schema name> in models/schema.yml
Before running any tests, install dependencies and seed the test data.

```bash
dbt deps
dbt seed
```

Seeded data is located in the **seeds/** directory.

---

# 🧪 Test Cases

This project includes multiple test groups, each representing a different profiling scenario.

---

## 1. Full profiling on two tables

```bash
dbt run --select full_2_tables_profiles
dbt test --select full_2_tables_profiles
```

---

## 2. Profiling a single table with LIMIT applied

```bash
dbt run --select limit_1_table_profile
dbt test --select limit_1_table_profile
```

---

## 3. Simple profiling of one table with two different profile names

```bash
dbt run --select simple_1_table_2_profiles
dbt test --select simple_1_table_2_profiles
```

---

## 4. Comparing two profile snapshots (base vs not_null_comparing)

```bash
dbt test --select source:<your schema name>.base_to_not_null_comparing
```

This validates the **comparing_profiles_test** behavior.

---

## 5. Profiling a SQL statement instead of a table

```bash
dbt run --select sql_statement_profile
dbt test --select sql_statement_profile
```

This uses **SQL_to_Profile** mode to validate profiling on arbitrary SQL queries.

---

## 6. Running the profiling macro directly (without materialization)

Profiler macros can be invoked standalone to generate profiles outside the dbt materialization flow.  


### Example:

```bash
dbt run-operation create_profile --args "{
  'database_name':'dev',
  'schema_name':'<your schema name>',
  'table_name':'sample2',
  'profiles_db':'dev',
  'profiles_schema':'<your schema name>',
  'profiles_table':'profile_from_macros',
  'profile_name':'sample2_profile',
  'include_columns':['num_longtail'],
  'include_stats_numeric':['min']
}"
```
The table with profile created in the macros is added in the projct as a source. See models/schema.yml

Validate the generated profile:

```bash
dbt test --select source:<your schema name>.profile_from_macros
```

---

# ⚠️ Note on `generate_schema_name`

Your `dbt_project.yml` should include:

```yaml
generate_schema_name: your_function
```

This ensures **tests** are written to the correct schema.  
Without this, dbt may create schemas automatically, making validation more difficult.

---

# ✔ Summary

This integration test project covers:

- Profiling multiple tables  
- Profiling with LIMIT  
- Multiple profiles for the same table  
- Comparing profile snapshots  
- Profiling arbitrary SQL  
- Running macros directly  
- Testing profile outputs in custom schemas  

