# Load a parquet via a cached arrow::open_dataset reference (one read of
# parquet metadata per file, per session) and apply panel-specific filters
# lazily so downstream filter_data + summarise push predicates down into
# the parquet row groups instead of materializing the whole file first.

.dataset_cache <- new.env(parent = emptyenv())

#' Open a panel's parquet as a lazy arrow Dataset.
#'
#' Memoised per `path` for the session so repeated panel switches don't
#' re-read parquet metadata. The returned object is lazy — predicates
#' from `filter_data()` push down into the row-group scan.
#'
#' Applies two panel-specific filters here, before downstream code sees
#' the data: outlier clamps on DAF count / total assets, and a
#' `!is.na(dollar_col)` filter on dollar-metric DAF views (since
#' `daf.parquet` covers every BMF-active cell, including those with no
#' DAF activity where the dollar columns are NA).
#'
#' @param path Path to the parquet on disk.
#' @param cols Character vector of columns to select. NULL = all.
#' @return A lazy arrow Dataset reference, optionally column-subset and
#'   pre-filtered.
dataloader <- function(path, cols = NULL) {
  in_shiny <- !is.null(shiny::getDefaultReactiveDomain())
  if (in_shiny) shinycssloaders::showPageSpinner()

  key <- normalizePath(path, mustWork = FALSE)
  ds <- .dataset_cache[[key]]
  if (is.null(ds)) {
    ds <- arrow::open_dataset(path)
    .dataset_cache[[key]] <- ds
  }
  data_select <- if (is.null(cols)) ds else dplyr::select(ds, dplyr::all_of(cols))

  if ("Total Assets" %in% cols) {
    data_select <- dplyr::filter(data_select, `Total Assets` <= 1e14)
  }
  # daf.parquet covers every BMF-active cell (the fund count and the dollar
  # metrics are NA for no-DAF cells). Count and dollar DAF views must exclude
  # those so breakdowns don't render 0 entries; DAF Proportion keeps them as
  # the denominator. The fund count has no upper limit here: the data build
  # blanks counts that are reporting errors (ADR 0062), and a limit would
  # also hide the largest sponsors.
  if (grepl("daf\\.parquet$", path)) {
    dollar_col <- intersect(c("Number of DAFs", "Total Contributions", "Total Grants", "Total Value"), cols)
    if (length(dollar_col) == 1 && !("Has DAF" %in% cols)) {
      data_select <- dplyr::filter(data_select, !is.na(!!rlang::sym(dollar_col)))
    }
  }
  # Government grants and program-related investments are single
  # dollar-metric panels covering every BMF-active cell — most filers
  # report none, so the metric is NA for the majority of cells. Drop
  # those (same rationale as the DAF dollar views) so breakdowns don't
  # render $0 entries for organizations that simply didn't report.
  na_drop_metric <- if (grepl("government_grants\\.parquet$", path)) {
    "Total Government Grants"
  } else if (grepl("program_related_investments\\.parquet$", path)) {
    "Total Program-Related Investments"
  } else {
    NULL
  }
  if (!is.null(na_drop_metric) && na_drop_metric %in% cols) {
    data_select <- dplyr::filter(data_select, !is.na(!!rlang::sym(na_drop_metric)))
  }

  if (in_shiny) shinycssloaders::hidePageSpinner()
  data_select
}
