read_source_registry <- function(path = "config/sources.csv") {
  data.table::fread(path, na.strings = c("", "NA"))
}

progress_message <- function(format, ...) {
  message(sprintf(
    "[%s] %s",
    format(Sys.time(), "%Y-%m-%d %H:%M:%S"),
    sprintf(format, ...)
  ))
  flush.console()
}

fresh_cache_keys <- function(cache, key, checked_at = "checked_at",
                             max_age_days = Inf) {
  if (!nrow(cache)) return(character())
  if (!is.finite(max_age_days)) return(unique(cache[[key]]))
  if (!checked_at %in% names(cache)) return(character())
  checked <- as.POSIXct(cache[[checked_at]], tz = "UTC")
  cutoff <- Sys.time() - as.difftime(max_age_days, units = "days")
  unique(cache[[key]][!is.na(checked) & checked >= cutoff])
}

download_source <- function(source_row, destination_dir = "data-raw") {
  stopifnot(nrow(source_row) == 1L)
  dir.create(destination_dir, recursive = TRUE, showWarnings = FALSE)

  extension <- if (identical(source_row$format, "json.gz")) ".json.gz" else ""
  destination <- file.path(destination_dir, paste0(source_row$source_id, extension))
  temporary <- paste0(destination, ".part")

  response <- httr::GET(
    source_row$url,
    httr::user_agent(paste(
      "local-rags-rss/0.1",
      "(+https://github.com/jaytimm/local-rags-rss)"
    )),
    httr::timeout(120),
    httr::write_disk(temporary, overwrite = TRUE)
  )
  httr::stop_for_status(response)

  if (!file.rename(temporary, destination)) {
    unlink(temporary)
    stop("Could not move downloaded source into place: ", destination)
  }

  destination
}

write_stage1 <- function(stage1, output_dir = "data-intermediate") {
  dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)
  outlets_path <- file.path(output_dir, "source_outlets.csv")
  feeds_path <- file.path(output_dir, "feed_candidates.csv")
  data.table::fwrite(stage1$outlets, outlets_path)
  data.table::fwrite(stage1$feeds, feeds_path)
  c(outlets_path, feeds_path)
}
