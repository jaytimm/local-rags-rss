scalar_character <- function(record, field) {
  value <- record[[field]]
  if (is.null(value) || !length(value)) return(NA_character_)
  as.character(value[[1L]])
}

scalar_numeric <- function(record, field) {
  suppressWarnings(as.numeric(scalar_character(record, field)))
}

normalize_source_url <- function(url) {
  url <- trimws(url)
  url[!nzchar(url)] <- NA_character_
  sub("/+$", "", url)
}

ingest_3dlnews <- function(path) {
  source <- jsonlite::fromJSON(path, simplifyVector = FALSE)
  outlet_parts <- list()
  feed_parts <- list()
  part <- 0L

  for (state_abbr in names(source)) {
    records <- source[[state_abbr]][["newspaper"]]
    if (is.null(records)) next

    for (record_number in seq_along(records)) {
      record <- records[[record_number]]
      part <- part + 1L
      source_record_id <- sprintf("3dlnews:%s:%05d", state_abbr, record_number)
      homepage <- normalize_source_url(scalar_character(record, "website"))
      source_lists <- scalar_character(record, "extracted-from")

      outlet_parts[[part]] <- data.table::data.table(
        source_record_id = source_record_id,
        source_id = "3dlnews",
        outlet = scalar_character(record, "name"),
        state = scalar_character(record, "us-state"),
        state_abbr = state_abbr,
        county = scalar_character(record, "city-county-name"),
        fips = scalar_character(record, "fips"),
        latitude = scalar_numeric(record, "city-county-lat"),
        longitude = scalar_numeric(record, "city-county-long"),
        homepage = homepage,
        media_type = scalar_character(record, "media-class"),
        source_lists = source_lists
      )

      feeds <- record[["rss"]]
      if (is.null(feeds) || !length(feeds)) next
      feeds <- as.character(unlist(feeds, use.names = FALSE))
      feeds <- feeds[nzchar(trimws(feeds))]
      if (!length(feeds)) next

      resolved <- vapply(
        feeds,
        function(feed) {
          feed <- utils::URLencode(feed)
          if (grepl("^https?://", feed, ignore.case = TRUE)) return(feed)
          if (is.na(homepage)) return(feed)
          xml2::url_absolute(feed, paste0(homepage, "/"))
        },
        character(1)
      )
      feed_parts[[part]] <- data.table::data.table(
        feed_candidate_id = sprintf("%s:%02d", source_record_id, seq_along(feeds)),
        source_record_id = source_record_id,
        source_id = "3dlnews",
        homepage = homepage,
        feed_url_raw = feeds,
        feed_url = resolved,
        discovery_method = "source_supplied",
        candidate_status = "unverified"
      )
    }
  }

  outlets <- data.table::rbindlist(outlet_parts, use.names = TRUE, fill = TRUE)
  feeds <- data.table::rbindlist(feed_parts, use.names = TRUE, fill = TRUE)
  data.table::setorder(outlets, state_abbr, outlet, source_record_id)
  data.table::setorder(feeds, source_record_id, feed_candidate_id)
  list(outlets = outlets, feeds = feeds)
}

check_stage1 <- function(stage1) {
  stopifnot(
    data.table::is.data.table(stage1$outlets),
    data.table::is.data.table(stage1$feeds),
    !anyDuplicated(stage1$outlets$source_record_id),
    !anyDuplicated(stage1$feeds$feed_candidate_id),
    all(stage1$feeds$source_record_id %in% stage1$outlets$source_record_id),
    all(stage1$outlets$media_type == "newspaper"),
    all(!is.na(stage1$feeds$feed_url) & nzchar(stage1$feeds$feed_url))
  )
  invisible(stage1)
}
