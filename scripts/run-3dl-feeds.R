args <- commandArgs(trailingOnly = TRUE)
option <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (!length(hit)) default else sub(paste0("^--", name, "="), "", hit[[1L]])
}

invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

limit <- as.numeric(option("limit", "Inf"))
cores <- as.integer(option("cores", "4"))
timeout <- as.numeric(option("timeout", "12"))
batch_size <- as.integer(option("batch-size", "25"))
max_age_days <- as.numeric(option("max-age-days", "Inf"))
outlets <- data.table::fread("data-intermediate/source_outlets.csv")
feeds <- data.table::fread("data-intermediate/feed_candidates.csv")

progress_message(
  "Run configuration: limit=%s; cores=%d; timeout=%ss; batch_size=%d; max_age_days=%s",
  if (is.finite(limit)) format(limit) else "all", cores, timeout, batch_size,
  if (is.finite(max_age_days)) format(max_age_days) else "never"
)

flow <- run_3dl_feeds(
  outlets, feeds, timeout = timeout, cores = cores, limit = limit,
  batch_size = batch_size, max_age_days = max_age_days
)
paths <- write_3dl_flow(flow)

cat(sprintf(
  "Validated %d supplied candidates; checked %d homepages; validated %d discovered candidates.\n",
  nrow(flow$supplied_validation),
  nrow(flow$homepage_checks),
  nrow(flow$discovered_validation)
))
cat(paste(paths, collapse = "\n"), "\n")
