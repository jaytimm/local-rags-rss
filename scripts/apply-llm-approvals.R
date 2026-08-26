invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

overrides <- high_confidence_approval_overrides(
  llm_results = data.table::fread("data-intermediate/llm_review.csv"),
  workbench = data.table::fread("data-intermediate/review_workbench.csv"),
  canonical = data.table::fread("output/local_rags_rss.csv"),
  existing_overrides = data.table::fread("config/feed_overrides.csv")
)
data.table::fwrite(overrides, "config/feed_overrides.csv")
progress_message(
  "Override table written: %d decisions; %d high-confidence LLM approvals",
  nrow(overrides),
  overrides[grepl("^ellmer:", reviewed_by), .N]
)
