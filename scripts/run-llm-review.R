args <- commandArgs(trailingOnly = TRUE)
option <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (!length(hit)) default else sub(paste0("^--", name, "="), "", hit[[1L]])
}

invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))
workbench <- data.table::fread("data-intermediate/review_workbench.csv")
results <- run_llm_review(
  workbench,
  model = option("model", llm_review_model),
  limit = as.numeric(option("limit", "Inf")),
  batch_size = as.integer(option("batch-size", "50")),
  max_active = as.integer(option("max-active", "10")),
  rpm = as.integer(option("rpm", "500"))
)
progress_message(
  "LLM review results: %d rows; %s",
  nrow(results),
  paste(
    results[, .N, by = .(decision, confidence)][order(decision, confidence),
      paste0(decision, "/", confidence, "=", N)],
    collapse = "; "
  )
)
