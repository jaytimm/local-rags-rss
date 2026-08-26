args <- commandArgs(trailingOnly = TRUE)
option <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (!length(hit)) default else sub(paste0("^--", name, "="), "", hit[[1L]])
}

invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))
review <- data.table::fread("data-intermediate/reconciliation_review.csv")
evidence <- collect_review_evidence(
  review,
  timeout = as.numeric(option("timeout", "10")),
  cores = as.integer(option("cores", "4")),
  batch_size = as.integer(option("batch-size", "25")),
  max_age_days = as.numeric(option("max-age-days", "Inf"))
)
data.table::fwrite(evidence, "data-intermediate/review_evidence.csv")
workbench <- prepare_review_workbench(evidence)
data.table::fwrite(workbench, "data-intermediate/review_workbench.csv")
progress_message(
  "Review evidence complete: %d rows; workbench recommendations: %s",
  nrow(evidence),
  paste(
    workbench[, .N, by = review_recommendation][order(-N),
      paste0(review_recommendation, "=", N)],
    collapse = "; "
  )
)
