# SAP HANA Retail Sales ETL (R)

An ETL (extract, transform, load) project that prepares public retail sales data for SAP HANA. It is written in R and builds the star schema designed for the fictional retail chain **BrightMart Retail**: one sales fact table and four dimension tables.

The full explanation, diagrams and analysis of challenges are in the accompanying report (`SAP_HANA_ETL_Report_Week2_R_v4.docx`).

## Data source

- **Dataset:** Superstore Sales ("Superstore Dataset - Final") from Kaggle: https://www.kaggle.com/datasets/vivek468/superstore-dataset-final
- **Size:** 9,994 order lines, 21 columns (orders, customers, locations, products, sales, quantity, discount, profit)
- The raw file is **not** included in this repository. Download it from Kaggle (free account needed) and check the dataset's licence before sharing any copy.

## What is in this repository

| File | Rows | Description |
|---|---|---|
| `FACT_SALES.csv` | 9,993 | One row per order line, with the keys of the four dimensions and the measures (quantity, discount, sales, cost, profit) |
| `DIM_CUSTOMER.csv` | 793 | One row per customer, with the latest location, validity dates and a synthetic email |
| `DIM_PRODUCT.csv` | 1,862 | One row per product (ID, name, category, sub-category) |
| `DIM_STORE.csv` | 604 | One row per Region / State / City / Country, with a generated store ID and name |
| `DIM_DATE.csv` | 1,461 | One row per day for the four full calendar years covered by the orders |
| `etl.R` | | The R script that produces the five files (add your script here) |
| `SAP_HANA_ETL_Report_Week2_R_v4.docx` | | The report |

Each CSV has exactly the columns of the matching SAP HANA table, in the same order, so it can be imported without extra column mapping.

## The ETL process

1. **Extract:** read the CSV with every column as text, check the file encoding (UTF-8, otherwise Windows-1252), and profile the data for duplicates and conflicting descriptions.
2. **Transform:**
   - Clean: standardise column names, trim text, parse dates with an explicit format, set numeric types, round amounts, set aside rows that break business rules, remove exact duplicates.
   - Derive fields the source does not have: cost (sales minus profit), order line number, date key (YYYYMMDD), store, a synthetic email and integer surrogate keys.
   - Build the five tables and run quality checks (row counts preserved, no missing keys, unique order line key, every date key present, sales = cost + profit).
3. **Load:** the load into SAP HANA (staging schema, then `INSERT ... SELECT` into the data model, then `MERGE DELTA`) is prepared in the report but has **not been run** (see Status).

## Results of the run

- 9,994 source rows, 0 rejected, 1 exact duplicate removed, giving 9,993 order lines
- All quality checks passed
- Control totals: sales about 2,296,919, profit about 286,409, quantity 37,871
- 32 product IDs had more than one product name (the latest name was used)

## Status

The load into SAP HANA has not been executed because no SAP HANA instance was available: the free SAP BTP trial that provides SAP HANA Cloud was offline at the time of writing. The checks that need the database are marked as pending in the report. The tables can be loaded later with the code in the report or with the **Import Data** function of SAP HANA Database Explorer (load the four dimension tables first and `FACT_SALES` last).

## How to reproduce

Requirements: R 4.1 or later with the packages `readr`, `dplyr`, `stringr` and `lubridate`. The load step additionally needs `DBI`, `odbc` and the SAP HANA ODBC driver (installed with the SAP HANA client).

```r
install.packages(c("tidyverse", "DBI", "odbc"))
```

1. Download the Superstore CSV from Kaggle and save it on your computer.
2. Open `etl.R` in RStudio and set the working directory (Session, Set Working Directory).
3. Run the script from top to bottom. It asks you to select the CSV file.
4. The five cleaned tables are written to a folder called `output`. Rejected rows (if any) and product name conflicts are written to `rejected_rows.csv` and `product_name_conflicts.csv`.

Connection details for the optional load step are read from the environment settings `HANA_HOST`, `HANA_PORT`, `HANA_USER` and `HANA_PASSWORD`. Never write a password in the script.

## Notes and assumptions

- Cost is derived as sales minus profit, which assumes profit = sales - cost.
- Store data is not in the source. Stores are derived from region, state and city.
- `EMAIL` is synthetic test data generated from the customer ID.
- `UNIT_LIST_PRICE` and `STORE_TYPE` are empty because the source has no such data.
- The customer's location in the source is the ship-to address, so a customer can appear with several cities. The latest one is kept, and full history tracking is left as a next step.

## Author

Sameer Kamble
