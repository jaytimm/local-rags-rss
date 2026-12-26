# Weekly item collection: pull every catalog feed and save a compact,
# gzipped snapshot (url, title, date, feed, short description).
#
#   Rscript scripts/collect-items.R [--cores=16]

args <- commandArgs(trailingOnly = TRUE)
cores <- as.integer(sub("^--cores=", "", c(grep("^--cores=", args, value = TRUE), "--cores=16")[1]))

library(data.table)
catalog <- fread("output/local_rags_rss.csv", colClasses = "character")
items <- suppressWarnings(textpress::fetch_rss(catalog$feed_url, cores = cores))
items[, description := substr(trimws(gsub("<[^>]+>|\\s+", " ", description)), 1, 280)]
items <- unique(items[, .(url, title, published_at, feed_url, description)], by = "url")

dir.create("output/items", showWarnings = FALSE)
path <- file.path("output/items", paste0(Sys.Date(), ".csv.gz"))
fwrite(items, path)
cat(sprintf("Wrote %s: %d items from %d feeds (%.1f MB)\n", path, nrow(items),
            uniqueN(items$feed_url), file.size(path) / 1e6))
