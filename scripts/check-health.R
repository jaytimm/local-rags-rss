# Two-step feed health check; writes output/health/YYYY-MM-DD-{feeds,items}.csv
#
#   Rscript scripts/check-health.R [--cores=16] [--limit=N] [--n-per-feed=3]

args <- commandArgs(trailingOnly = TRUE)
option <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (!length(hit)) default else sub(paste0("^--", name, "="), "", hit[[1L]])
}

invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

cores <- as.integer(option("cores", "16"))
limit <- as.integer(option("limit", NA))
n_per_feed <- as.integer(option("n-per-feed", "3"))

catalog <- data.table::fread("output/local_rags_rss.csv",
                             colClasses = "character")
if (!is.na(limit)) catalog <- catalog[sample(.N, min(limit, .N))]

t0 <- Sys.time()
feeds <- check_feeds(catalog, cores = cores)
cat("Step 1:", format(round(difftime(Sys.time(), t0, units = "mins"), 1)), "\n")
print(feeds[, .N, by = status])

t1 <- Sys.time()
res <- check_text(feeds, n_per_feed = n_per_feed, cores = cores)
health <- res$feeds
cat("Step 2:", format(round(difftime(Sys.time(), t1, units = "mins"), 1)), "\n")
print(health[!is.na(text_rate),
             .(feeds = .N, mean_text_rate = round(mean(text_rate), 2))])

dir <- if (is.na(limit)) "output/health" else "data-intermediate/health-test"
dir.create(dir, recursive = TRUE, showWarnings = FALSE)
feeds_path <- file.path(dir, paste0(Sys.Date(), "-feeds.csv"))
items_path <- file.path(dir, paste0(Sys.Date(), "-items.csv"))
data.table::fwrite(health, feeds_path)
data.table::fwrite(res$items, items_path)
cat("Wrote", feeds_path, "and", items_path, "\n")
