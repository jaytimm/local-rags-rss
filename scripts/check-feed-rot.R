args <- commandArgs(trailingOnly = TRUE)
option <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (!length(hit)) default else sub(paste0("^--", name, "="), "", hit[[1L]])
}

invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

resource_path <- option("resource", "output/local_rags_rss.csv")
history_path <- option("history", "data-intermediate/feed_rot_history.csv")
latest_path <- option("latest", "data-intermediate/feed_rot_latest.csv")
persistent_path <- option(
  "persistent",
  "data-intermediate/feed_rot_persistent.csv"
)
replacement_path <- option(
  "replacements",
  "data-intermediate/feed_rot_replacements.csv"
)
cores <- as.integer(option("cores", "4"))
timeout <- as.numeric(option("timeout", "12"))
persistent_after <- as.integer(option("persistent-after", "2"))
rediscover <- tolower(option("rediscover", "true")) %in% c("true", "1", "yes")

resource <- data.table::fread(resource_path, colClasses = "character")
history <- if (file.exists(history_path)) {
  data.table::fread(history_path)
} else {
  data.table::data.table()
}

progress_message(
  "Checking %d published feeds; persistent_after=%d; rediscover=%s",
  nrow(resource), persistent_after, rediscover
)
result <- check_feed_rot(
  resource,
  history = history,
  timeout = timeout,
  cores = cores,
  persistent_after = persistent_after,
  rediscover = rediscover
)

dir.create(dirname(history_path), recursive = TRUE, showWarnings = FALSE)
data.table::fwrite(result$history, history_path)
data.table::fwrite(result$latest, latest_path)
data.table::fwrite(result$persistent_failures, persistent_path)
data.table::fwrite(result$replacement_candidates, replacement_path)

cat(sprintf(
  paste0(
    "Checked %d feeds: %d usable, %d current failures, ",
    "%d persistent failures, %d replacement candidates.\n"
  ),
  nrow(result$latest),
  sum(result$latest$usable),
  sum(!result$latest$usable),
  nrow(result$persistent_failures),
  nrow(result$replacement_candidates)
))
cat(paste(
  c(history_path, latest_path, persistent_path, replacement_path),
  collapse = "\n"
), "\n")
