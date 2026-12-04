install.packages(c("tidyverse", "DBI", "odbc"))

library(readr)
library(dplyr)
library(stringr)
library(lubridate)

SRC <- file.choose()      # select the Superstore CSV in the window that opens

read_source <- function(path) {
  # readr does not warn about invalid UTF-8, so test the bytes explicitly
  ok <- all(validUTF8(readLines(path, warn = FALSE)))
  enc <- if (ok) "UTF-8" else "windows-1252"
  read_csv(path, col_types = cols(.default = col_character()),
           locale = locale(encoding = enc))
}

raw <- read_source(SRC)
dim(raw)
colSums(is.na(raw))

cat("exact duplicates:", sum(duplicated(select(raw, -`Row ID`))), "\n")
cat("customers:", n_distinct(raw$`Customer ID`),
    "| products:", n_distinct(raw$`Product ID`), "\n")
cat("product IDs with more than one name:",
    raw |> group_by(`Product ID`) |>
      summarise(n = n_distinct(`Product Name`)) |> filter(n > 1) |> nrow(), "\n")
cat("customers with more than one city:",
    raw |> group_by(`Customer ID`) |>
      summarise(n = n_distinct(City)) |> filter(n > 1) |> nrow(), "\n")

df <- raw
names(df) <- names(df) |> str_trim() |> str_to_upper() |>
  str_replace_all("[- ]", "_")
df <- df |> mutate(across(everything(), str_trim))

parse_dates <- function(x) {
  # Try US format, then day-first; fail loudly if neither fits
  for (fmt in c("%m/%d/%Y", "%d/%m/%Y")) {
    d <- as.Date(x, format = fmt)
    if (!anyNA(d)) return(d)
  }
  stop("Date format not recognised")
}

df <- df |> mutate(
  ORDER_DATE = parse_dates(ORDER_DATE),
  ROW_ID     = as.integer(ROW_ID),
  QUANTITY   = as.integer(QUANTITY),
  DISCOUNT   = round(as.numeric(DISCOUNT), 4),
  SALES      = round(as.numeric(SALES), 2),
  PROFIT     = round(as.numeric(PROFIT), 2))
stopifnot(all(colSums(is.na(df[c("QUANTITY", "DISCOUNT", "SALES", "PROFIT")])) == 0))

# Business rules: rejected rows go to a file, they are not silently lost
bad <- with(df, DISCOUNT < 0 | DISCOUNT > 1 | QUANTITY <= 0 | SALES < 0 |
              is.na(ORDER_ID) | is.na(CUSTOMER_ID) | is.na(PRODUCT_ID))
write_csv(df[bad, ], "rejected_rows.csv")
df <- df[!bad, ]

before <- nrow(df)
df <- df[!duplicated(select(df, -ROW_ID)), ]
cat("rejected:", sum(bad), "| duplicates removed:", before - nrow(df), "\n")

df <- df |>
  arrange(ORDER_ID, ROW_ID) |>
  group_by(ORDER_ID) |>
  mutate(ORDER_LINE_NO = row_number()) |>
  ungroup() |>
  mutate(COST_AMOUNT = round(SALES - PROFIT, 2),
         DATE_KEY    = as.integer(format(ORDER_DATE, "%Y%m%d")))

# DIM_DATE: every day of every year covered by the orders
first <- floor_date(min(df$ORDER_DATE), "year")
last  <- ceiling_date(max(df$ORDER_DATE), "year") - days(1)
dim_date <- tibble(FULL_DATE = seq(first, last, by = "day")) |>
  mutate(DATE_KEY     = as.integer(format(FULL_DATE, "%Y%m%d")),
         CAL_DAY      = day(FULL_DATE),
         CAL_MONTH    = month(FULL_DATE),
         MONTH_NAME   = month.name[month(FULL_DATE)],
         CAL_QUARTER  = quarter(FULL_DATE),
         CAL_YEAR     = year(FULL_DATE),
         WEEK_OF_YEAR = isoweek(FULL_DATE),
         IS_WEEKEND   = as.integer(wday(FULL_DATE, week_start = 1) >= 6)) |>
  select(DATE_KEY, FULL_DATE, CAL_DAY, CAL_MONTH, MONTH_NAME,
         CAL_QUARTER, CAL_YEAR, WEEK_OF_YEAR, IS_WEEKEND)

# DIM_STORE: one store per Region / State / City / Country
dim_store <- df |>
  distinct(REGION, STATE, CITY, COUNTRY) |>
  arrange(REGION, STATE, CITY) |>
  mutate(STORE_KEY  = row_number(),
         STORE_ID   = sprintf("S%04d", STORE_KEY),
         STORE_NAME = paste("BrightMart", CITY),
         STORE_TYPE = NA_character_)            # not in the source

# DIM_PRODUCT: latest description wins; conflicts are logged
df |> group_by(PRODUCT_ID) |>
  summarise(NAMES = n_distinct(PRODUCT_NAME)) |> filter(NAMES > 1) |>
  write_csv("product_name_conflicts.csv")
dim_product <- df |>
  arrange(ORDER_DATE, ROW_ID) |>
  group_by(PRODUCT_ID) |> slice_tail(n = 1) |> ungroup() |>
  select(PRODUCT_ID, PRODUCT_NAME, CATEGORY, SUB_CATEGORY) |>
  arrange(PRODUCT_ID) |>
  mutate(PRODUCT_KEY = row_number(),
         UNIT_LIST_PRICE = NA_real_)            # not in the source

# DIM_CUSTOMER: latest location wins; first order date starts the validity
first_seen <- df |> group_by(CUSTOMER_ID) |>
  summarise(VALID_FROM = min(ORDER_DATE))
dim_customer <- df |>
  arrange(ORDER_DATE, ROW_ID) |>
  group_by(CUSTOMER_ID) |> slice_tail(n = 1) |> ungroup() |>
  select(CUSTOMER_ID, CUSTOMER_NAME, SEGMENT, CITY, STATE, COUNTRY) |>
  left_join(first_seen, by = "CUSTOMER_ID") |>
  arrange(CUSTOMER_ID) |>
  mutate(CUSTOMER_KEY = row_number(),
         EMAIL      = paste0(str_to_lower(CUSTOMER_ID), "@example.com"),
         VALID_TO   = as.Date("9999-12-31"),
         IS_CURRENT = 1L)

fact <- df |>
  left_join(select(dim_customer, CUSTOMER_ID, CUSTOMER_KEY),
            by = "CUSTOMER_ID") |>
  left_join(select(dim_product, PRODUCT_ID, PRODUCT_KEY),
            by = "PRODUCT_ID") |>
  left_join(select(dim_store, REGION, STATE, CITY, COUNTRY, STORE_KEY),
            by = c("REGION", "STATE", "CITY", "COUNTRY")) |>
  rename(DISCOUNT_PCT = DISCOUNT, SALES_AMOUNT = SALES,
         PROFIT_AMOUNT = PROFIT)

stopifnot(nrow(fact) == nrow(df))                      # joins kept every row
stopifnot(!anyNA(fact$CUSTOMER_KEY), !anyNA(fact$PRODUCT_KEY),
          !anyNA(fact$STORE_KEY))
stopifnot(anyDuplicated(fact[c("ORDER_ID", "ORDER_LINE_NO")]) == 0)
stopifnot(all(fact$DATE_KEY %in% dim_date$DATE_KEY))
stopifnot(max(abs(fact$SALES_AMOUNT - fact$COST_AMOUNT -
                    fact$PROFIT_AMOUNT)) < 0.011)

frames <- list(
  DIM_DATE     = dim_date,
  DIM_CUSTOMER = rename(dim_customer, STATE_PROVINCE = STATE),
  DIM_PRODUCT  = dim_product,
  DIM_STORE    = rename(dim_store, STATE_PROVINCE = STATE),
  FACT_SALES   = fact)

# Control totals to compare with HANA after the load
fact |> summarise(sales = sum(SALES_AMOUNT), profit = sum(PROFIT_AMOUNT),
                  quantity = sum(QUANTITY))


dir.create("output", showWarnings = FALSE)
for (t in names(frames)) {
  write_csv(frames[[t]], file.path("output", paste0(t, ".csv")), na = "")
}

bq1 <- fact |>
  mutate(CAL_YEAR = year(ORDER_DATE), CAL_MONTH = month(ORDER_DATE)) |>
  group_by(REGION, CAL_YEAR, CAL_MONTH) |>
  summarise(REVENUE = sum(SALES_AMOUNT), PROFIT = sum(PROFIT_AMOUNT),
            .groups = "drop") |>
  arrange(CAL_YEAR, CAL_MONTH, REGION)
head(bq1, 12)

cat("Rows in source file:", nrow(raw), "\n")
cat("Rejected rows:", sum(bad), "\n")
cat("Rows after cleaning:", nrow(df), "\n")
print(sapply(frames, nrow))                      # rows per table
print(fact |> summarise(sales = sum(SALES_AMOUNT),
                        profit = sum(PROFIT_AMOUNT),
                        quantity = sum(QUANTITY)))
cat("Products with conflicting names:",
    nrow(read_csv("product_name_conflicts.csv", show_col_types = FALSE)), "\n")
print(head(bq1, 12))                             # BQ1 result
list.files("output")                             # the five CSV files

COLUMNS <- list(
  DIM_DATE = c("DATE_KEY", "FULL_DATE", "CAL_DAY", "CAL_MONTH", "MONTH_NAME",
               "CAL_QUARTER", "CAL_YEAR", "WEEK_OF_YEAR", "IS_WEEKEND"),
  DIM_CUSTOMER = c("CUSTOMER_KEY", "CUSTOMER_ID", "CUSTOMER_NAME", "SEGMENT",
                   "EMAIL", "CITY", "STATE_PROVINCE", "COUNTRY",
                   "VALID_FROM", "VALID_TO", "IS_CURRENT"),
  DIM_PRODUCT = c("PRODUCT_KEY", "PRODUCT_ID", "PRODUCT_NAME", "CATEGORY",
                  "SUB_CATEGORY", "UNIT_LIST_PRICE"),
  DIM_STORE = c("STORE_KEY", "STORE_ID", "STORE_NAME", "CITY",
                "STATE_PROVINCE", "REGION", "COUNTRY", "STORE_TYPE"),
  FACT_SALES = c("ORDER_ID", "ORDER_LINE_NO", "DATE_KEY", "CUSTOMER_KEY",
                 "PRODUCT_KEY", "STORE_KEY", "SHIP_MODE", "QUANTITY",
                 "DISCOUNT_PCT", "SALES_AMOUNT", "COST_AMOUNT",
                 "PROFIT_AMOUNT"))

dir.create("output", showWarnings = FALSE)
for (t in names(frames)) {
  write_csv(frames[[t]][COLUMNS[[t]]], file.path("output", paste0(t, ".csv")), na = "")
}
sapply(list.files("output", full.names = TRUE), function(f) ncol(read_csv(f, show_col_types = FALSE)))
