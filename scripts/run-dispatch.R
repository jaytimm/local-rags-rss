# Build one Data Center Dispatch issue and render it into the blog.
#
#   Rscript scripts/run-dispatch.R             # regular: since last issue
#   Rscript scripts/run-dispatch.R --if-due    # regular, only if 13+ days since last
#   Rscript scripts/run-dispatch.R --baseline [--from=YYYY-MM-DD] [--to=..] [--date=..]
#
# The site shows only the latest issue plus a storylines box from the ledger;
# every issue's files stay under dispatch/issues/.

args <- commandArgs(trailingOnly = TRUE)
option <- function(name, default) {
  hit <- grep(paste0("^--", name, "="), args, value = TRUE)
  if (!length(hit)) default else sub(paste0("^--", name, "="), "", hit[[1L]])
}
baseline <- "--baseline" %in% args
source("dispatch/R/dispatch.R")
source("dispatch/R/render.R")

issues_root <- file.path(dispatch_config$dispatch_dir, "issues")
past <- sort(list.dirs(issues_root, recursive = FALSE))
today <- as.Date(option("date", format(Sys.Date())))
until <- as.Date(option("to", format(today)))

# --if-due: only build an issue when the last one is at least 13 days old.
if ("--if-due" %in% args && length(past) &&
    as.numeric(today - as.Date(basename(tail(past, 1)))) < 13) {
  message("Last issue ", basename(tail(past, 1)), " is under 13 days old; not due.")
  quit(status = 0)
}

if (baseline || !length(past)) {
  mode <- "baseline"; since <- as.Date(option("from", "1900-01-01"))
  ledger <- list(); prev_lede <- ""; seen <- character()
} else {
  mode <- "regular"
  last <- tail(past, 1)
  since <- as.Date(basename(last)) - 3  # small overlap; `seen` dedupes
  ledger <- jsonlite::read_json(file.path(last, "ledger.json"))
  prev_lede <- jsonlite::read_json(file.path(last, "meta.json"))$lede
  seen <- unlist(lapply(past, function(d) readLines(file.path(d, "urls.txt"))))
}

message("Collecting hits ", since, " to ", until)
items <- dispatch_items(since = since, until = until, seen = seen)
message(nrow(items), " unique stories; scraping")
items <- dispatch_scrape(items)
message("Triage")
triaged <- dispatch_triage(items)
print(triaged[, .N, by = relevance])

n_core <- triaged[relevance == "core", .N]
if (mode == "regular" && n_core < dispatch_config$min_items) {
  message("Only ", n_core, " core stories; skipping this issue.")
  quit(status = 0)
}

message("Writing (", dispatch_config$write_model, ")")
raw <- dispatch_write(triaged, mode = mode, ledger = ledger,
                      prev_lede = prev_lede)
body <- dispatch_cite(raw, triaged)
message("Updating ledger")
ledger <- dispatch_ledger(triaged, ledger)

issue_dir <- file.path(issues_root, format(today))
dir.create(issue_dir, recursive = TRUE, showWarnings = FALSE)
paras <- strsplit(trimws(body), "\n\\s*\n")[[1]]
lede <- paras[!grepl("^#", paras)][1]
lede_plain <- gsub("\\s*\\(\\[[^)]*\\)\\)|\\[([^]]+)\\]\\([^)]+\\)", "\\1", lede)
words <- strsplit(lede_plain, "\\s+")[[1]]
lede_short <- if (length(words) > 45) paste(c(head(words, 45), "\u2026"), collapse = " ") else lede_plain

writeLines(raw, file.path(issue_dir, "issue_raw.md"))
writeLines(body, file.path(issue_dir, "issue.md"))
jsonlite::write_json(ledger, file.path(issue_dir, "ledger.json"),
                     auto_unbox = TRUE, pretty = TRUE)
data.table::fwrite(triaged[, .(id, date, outlet, state, relevance, place,
                               action, summary, numbers_ok, url, also)],
                   file.path(issue_dir, "triage.csv"))
writeLines(unlist(triaged$all_urls), file.path(issue_dir, "urls.txt"))
jsonlite::write_json(list(
  number = length(setdiff(past, issue_dir)) + 1L,
  date = format(today),
  label = if (mode == "baseline") "State of play" else sprintf("Issue %d", length(setdiff(past, issue_dir)) + 1L),
  mode = mode,
  coverage = paste(format(min(triaged$date), "%b %-d"), "\u2013", format(max(triaged$date), "%b %-d, %Y")),
  n_core = n_core,
  n_outlets = triaged[relevance == "core", data.table::uniqueN(outlet)],
  generated = format(Sys.time(), "%Y-%m-%d %H:%M UTC", tz = "UTC"),
  models = dispatch_config[c("triage_model", "write_model")],
  lede = lede, lede_short = lede_short
), file.path(issue_dir, "meta.json"), auto_unbox = TRUE, pretty = TRUE)

message("Rendering")
dispatch_render_latest(issues_root)
message("Done: ", issue_dir)
