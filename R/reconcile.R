url_parts <- function(url) {
  if (is.na(url) || !nzchar(url) || !grepl("^https?://", url, ignore.case = TRUE)) {
    return(list(host = NA_character_, path = NA_character_))
  }
  parsed <- tryCatch(httr::parse_url(url), error = function(error) NULL)
  if (is.null(parsed) || is.null(parsed$hostname)) {
    return(list(host = NA_character_, path = NA_character_))
  }
  host <- sub("^www[.]", "", tolower(parsed$hostname))
  path <- parsed$path
  if (is.null(path) || !nzchar(path)) path <- ""
  path <- sub("/(index[.](html?|php))$", "", path, ignore.case = TRUE)
  path <- sub("/+$", "", path)
  list(host = host, path = path)
}

url_host <- function(url) {
  vapply(url, function(value) url_parts(value)$host, character(1))
}

homepage_key <- function(url) {
  vapply(url, function(value) {
    parts <- url_parts(value)
    if (is.na(parts$host)) return(NA_character_)
    paste0(parts$host, if (nzchar(parts$path)) paste0("/", parts$path) else "")
  }, character(1))
}

slug_id <- function(value) {
  value <- tolower(value)
  value <- gsub("[^a-z0-9]+", "-", value)
  value <- gsub("(^-|-$)", "", value)
  substr(value, 1L, 120L)
}

outlet_name_key <- function(value) {
  value <- tolower(value)
  value <- sub("^the[[:space:]]+", "", value)
  value <- sub("[[:space:]]+newspaper$", "", value)
  value <- gsub("[^a-z0-9]+", "-", value)
  gsub("(^-|-$)", "", value)
}

first_mode <- function(value) {
  value <- value[!is.na(value) & nzchar(as.character(value))]
  if (!length(value)) return(NA_character_)
  counts <- sort(table(value), decreasing = TRUE)
  names(counts)[[1L]]
}

choose_outlet_name <- function(value) {
  value <- unique(trimws(value[!is.na(value) & nzchar(value)]))
  if (!length(value)) return(NA_character_)
  cleaned <- sub("[[:space:]]+Newspaper$", "", value, ignore.case = TRUE)
  penalty <- grepl("Newspaper$", value, ignore.case = TRUE)
  value[order(penalty, nchar(cleaned), cleaned)][[1L]] |>
    sub("[[:space:]]+Newspaper$", "", x = _, ignore.case = TRUE)
}

choose_homepage <- function(value) {
  value <- unique(value[!is.na(value) & nzchar(value)])
  if (!length(value)) return(NA_character_)
  value[order(!grepl("^https://", value), nchar(value), value)][[1L]]
}

reconcile_outlets <- function(outlets, homepage_checks) {
  outlets <- data.table::copy(outlets)
  homepage_checks <- data.table::copy(homepage_checks)
  homepage_checks <- homepage_checks[!duplicated(homepage, fromLast = TRUE)]
  check_rows <- match(outlets$homepage, homepage_checks$homepage)
  checked_final <- homepage_checks$final_homepage[check_rows]
  checked_status <- homepage_checks$homepage_status[check_rows]
  outlets[, effective_homepage := homepage]
  use_final <- !is.na(checked_status) & checked_status == "ok" &
    !is.na(checked_final) & nzchar(checked_final)
  outlets[use_final, effective_homepage := checked_final[use_final]]
  outlets[, original_homepage_host := url_host(homepage)]
  outlets[, effective_homepage_host := url_host(effective_homepage)]
  outlets[, name_key := outlet_name_key(outlet)]
  outlets[, locality_key := data.table::fifelse(
    !is.na(fips) & nzchar(fips),
    paste0("fips-", fips),
    data.table::fifelse(
      !is.na(county) & nzchar(county),
      paste0("county-", slug_id(county)),
      paste0("site-", slug_id(homepage_key(homepage)))
    )
  )]
  outlets[, identity_key := paste(locality_key, name_key, sep = "/")]
  outlets[is.na(name_key) | !nzchar(name_key), identity_key := paste0(
    locality_key, "/record-", source_record_id
  )]
  outlets[, reconciliation_key := paste(state_abbr, identity_key, sep = "|")]
  outlets[, outlet_id := paste0(
    "us-", tolower(state_abbr), "-", slug_id(identity_key)
  )]

  reconciled <- outlets[, .(
    outlet = choose_outlet_name(outlet),
    outlet_aliases = paste(sort(unique(outlet)), collapse = " | "),
    state = first_mode(state),
    state_abbr = first_mode(state_abbr),
    county = first_mode(county),
    fips = first_mode(fips),
    latitude = suppressWarnings(as.numeric(first_mode(latitude))),
    longitude = suppressWarnings(as.numeric(first_mode(longitude))),
    homepage = choose_homepage(effective_homepage),
    homepage_host = first_mode(url_host(effective_homepage)),
    source_record_count = .N,
    source_record_ids = paste(sort(source_record_id), collapse = " | "),
    source_lists = paste(sort(unique(source_lists[!is.na(source_lists)])), collapse = " | ")
  ), by = outlet_id]

  data.table::setorder(reconciled, state_abbr, outlet, outlet_id)
  list(outlets = reconciled, map = outlets)
}

name_tokens <- function(value) {
  value <- tolower(value)
  value <- gsub("[^a-z0-9]+", " ", value)
  tokens <- unlist(strsplit(trimws(value), "[[:space:]]+"), use.names = FALSE)
  stop <- c(
    "the", "a", "an", "and", "of", "for", "online", "homepage", "home",
    "latest", "rss", "feed", "feeds", "newspaper", "news", "daily", "weekly"
  )
  unique(tokens[nzchar(tokens) & !tokens %in% stop & nchar(tokens) > 1L])
}

feed_identity_check <- function(outlet, feed_title) {
  if (is.na(feed_title) || !nzchar(feed_title)) return("unknown")
  outlet_tokens <- name_tokens(outlet)
  title_tokens <- name_tokens(feed_title)
  if (!length(title_tokens)) return("unknown")
  if (!length(outlet_tokens)) return("unknown")
  if (length(intersect(outlet_tokens, title_tokens))) return("match")
  "mismatch"
}

feed_identity_overlap <- function(outlet, feed_title) {
  if (is.na(feed_title) || !nzchar(feed_title)) return(NA_real_)
  outlet_tokens <- name_tokens(outlet)
  title_tokens <- name_tokens(feed_title)
  if (!length(outlet_tokens) || !length(title_tokens)) return(NA_real_)
  length(intersect(outlet_tokens, title_tokens)) / length(outlet_tokens)
}

feed_scope <- function(feed_url, feed_title, outlet) {
  text <- tolower(paste(feed_url, feed_title))
  if (grepl("comments?([/_?=& -]|$)", text)) return("comments")
  topical <- c(
    "sports", "opinion", "editorial", "obituar", "business", "politics",
    "entertainment", "lifestyle", "weather", "crime", "education"
  )
  outlet_text <- tolower(outlet)
  hits <- topical[vapply(topical, grepl, logical(1), x = text)]
  hits <- hits[!vapply(hits, grepl, logical(1), x = outlet_text)]
  if (length(hits) || grepl("/(category|tag|author|topic)/", text)) {
    return("topical_likely")
  }
  if (grepl("/(feed|rss|rss[.]xml|index[.]xml|atom[.]xml|feed[.]atom)/?$", feed_url, ignore.case = TRUE)) {
    return("general_likely")
  }
  "unknown"
}

derive_feed_type <- function(feed_type, content_type, feed_url) {
  if (!is.na(feed_type) && nzchar(as.character(feed_type))) return(as.character(feed_type))
  content_type <- tolower(ifelse(is.na(content_type), "", content_type))
  feed_url <- tolower(ifelse(is.na(feed_url), "", feed_url))
  if (grepl("atom", content_type) || grepl("atom", feed_url)) return("atom")
  if (grepl("rss", content_type) || grepl("rss", feed_url)) return("rss")
  "rss_or_atom"
}

canonical_score <- function(freshness, scope, identity_check, identity_overlap, method,
                            item_count, feed_url) {
  freshness_score <- c(active = 400, quiet = 300, unknown = 250,
                       review = 100, stale = 0)[freshness]
  freshness_score[is.na(freshness_score)] <- 0
  scope_score <- c(general_likely = 200, unknown = 100,
                   topical_likely = -200, comments = -1000)[scope]
  identity_score <- c(match = 100, unknown = 0, mismatch = -400)[identity_check]
  method_score <- c(autodiscovery = 60, source_supplied = 50,
                    common_path = 20, cms_path = 20)[method]
  method_score[is.na(method_score)] <- 0
  overlap_score <- ifelse(is.na(identity_overlap), 0, round(identity_overlap * 150))
  simple <- grepl("/(feed|rss|rss[.]xml|index[.]xml|atom[.]xml|feed[.]atom)/?$",
                  feed_url, ignore.case = TRUE)
  freshness_score + scope_score + identity_score + overlap_score + method_score +
    ifelse(simple, 40, 0) + pmin(ifelse(is.na(item_count), 0, item_count), 50)
}

assemble_feed_audit <- function(outlet_map, supplied, discovered) {
  map_columns <- outlet_map[, .(
    source_record_id, outlet_id, outlet, state, state_abbr, homepage,
    effective_homepage, original_homepage_host, effective_homepage_host
  )]

  supplied_rows <- match(supplied$source_record_id, map_columns$source_record_id)
  supplied_audit <- cbind(
    map_columns[supplied_rows],
    data.table::data.table(candidate_origin = "supplied"),
    supplied[, .(
      candidate_url = feed_url, discovery_method, discovery_detail = NA_character_,
      final_url, http_status, content_type, feed_type, feed_title, item_count,
      article_link_count, latest_item_at, freshness, validation_status, error,
      checked_at
    )]
  )

  discovered_map <- merge(
    discovered,
    map_columns,
    by = "homepage",
    all.x = TRUE,
    allow.cartesian = TRUE,
    sort = FALSE
  )
  discovered_audit <- discovered_map[, .(
    source_record_id, outlet_id, outlet, state, state_abbr, homepage,
    effective_homepage, original_homepage_host, effective_homepage_host,
    candidate_origin = "discovered", candidate_url,
    discovery_method, discovery_detail, final_url, http_status, content_type,
    feed_type, feed_title, item_count, article_link_count, latest_item_at,
    freshness, validation_status, error, checked_at
  )]

  audit <- data.table::rbindlist(
    list(supplied_audit, discovered_audit), use.names = TRUE, fill = TRUE
  )
  audit[, canonical_feed_url := data.table::fifelse(
    !is.na(final_url) & grepl("^https?://", final_url, ignore.case = TRUE),
    final_url,
    candidate_url
  )]
  audit[, feed_type := mapply(
    derive_feed_type, feed_type, content_type, canonical_feed_url,
    USE.NAMES = FALSE
  )]
  audit[, identity_check := mapply(
    feed_identity_check, outlet, feed_title, USE.NAMES = FALSE
  )]
  audit[, identity_overlap := mapply(
    feed_identity_overlap, outlet, feed_title, USE.NAMES = FALSE
  )]
  audit[, redirect_check := data.table::fcase(
    is.na(original_homepage_host) | is.na(effective_homepage_host), "unknown",
    original_homepage_host == effective_homepage_host, "same_host",
    default = "different_host"
  )]
  audit[, scope := mapply(
    feed_scope, canonical_feed_url, feed_title, outlet, USE.NAMES = FALSE
  )]
  audit[, usable := validation_status == "valid" &
    freshness %in% c("active", "quiet", "unknown") &
    article_link_count > 0L & scope != "comments"]
  audit[, eligible_canonical := usable & identity_check != "mismatch" &
    !(candidate_origin == "discovered" & redirect_check == "different_host" &
        identity_check != "match")]
  audit[, score := canonical_score(
    freshness, scope, identity_check, identity_overlap, discovery_method, item_count,
    canonical_feed_url
  )]
  audit
}

apply_feed_overrides <- function(audit, overrides = NULL) {
  audit <- data.table::copy(audit)
  audit[, `:=`(
    override_decision = NA_character_,
    override_canonical = NA,
    override_note = NA_character_,
    override_reviewed_by = NA_character_,
    override_reviewed_at = NA_character_
  )]
  if (is.null(overrides) || !nrow(overrides)) return(audit)

  overrides <- data.table::copy(overrides)
  required <- c(
    "outlet_id", "feed_url", "decision", "canonical", "note",
    "reviewed_by", "reviewed_at"
  )
  missing <- setdiff(required, names(overrides))
  if (length(missing)) stop(
    "Override table is missing columns: ", paste(missing, collapse = ", ")
  )
  allowed <- c("approve", "reject", "keep_noncanonical")
  if (any(!overrides$decision %in% allowed)) stop(
    "Override decisions must be approve, reject, or keep_noncanonical."
  )
  if (anyDuplicated(paste(overrides$outlet_id, overrides$feed_url))) stop(
    "Override table contains duplicate outlet/feed decisions."
  )

  audit_key <- paste(audit$outlet_id, audit$canonical_feed_url)
  override_key <- paste(overrides$outlet_id, overrides$feed_url)
  if (any(!override_key %in% audit_key)) stop(
    "Override rows do not match the current audit: ",
    paste(override_key[!override_key %in% audit_key], collapse = ", ")
  )
  overrides[, canonical_value := tolower(as.character(canonical)) %in%
    c("true", "t", "1", "yes")
  ]
  override_rows <- match(audit_key, override_key)
  rows <- which(!is.na(override_rows))
  values <- override_rows[rows]

  audit[rows, `:=`(
    override_decision = overrides$decision[values],
    override_canonical = overrides$canonical_value[values],
    override_note = overrides$note[values],
    override_reviewed_by = overrides$reviewed_by[values],
    override_reviewed_at = overrides$reviewed_at[values]
  )]

  reject_rows <- rows[audit$override_decision[rows] == "reject"]
  audit[reject_rows, `:=`(usable = FALSE, eligible_canonical = FALSE)]
  keep_rows <- rows[audit$override_decision[rows] == "keep_noncanonical"]
  audit[keep_rows, eligible_canonical := FALSE]
  technically_usable <- audit$validation_status == "valid" &
    audit$freshness %in% c("active", "quiet", "unknown") &
    audit$article_link_count > 0L & audit$scope != "comments"
  approved_keys <- override_key[overrides$decision == "approve"]
  usable_approved_keys <- unique(audit_key[
    audit$override_decision == "approve" & technically_usable
  ])
  if (any(!approved_keys %in% usable_approved_keys)) stop(
    "Approved mappings without a technically usable audit row: ",
    paste(approved_keys[!approved_keys %in% usable_approved_keys], collapse = ", ")
  )
  approve_rows <- which(audit$override_decision == "approve" & technically_usable)
  audit[approve_rows, `:=`(usable = TRUE, eligible_canonical = TRUE)]
  canonical_rows <- approve_rows[audit$override_canonical[approve_rows] == TRUE]
  audit[canonical_rows, score := score + 10000L]
  audit
}

select_canonical_feeds <- function(reconciled_outlets, audit) {
  usable <- audit[usable == TRUE & !is.na(outlet_id)]
  data.table::setorder(
    usable, outlet_id, canonical_feed_url, -score, -latest_item_at
  )
  all_feeds <- usable[!duplicated(paste(outlet_id, canonical_feed_url))]
  eligible <- all_feeds[eligible_canonical == TRUE]
  data.table::setorder(
    eligible, outlet_id, -score, -identity_overlap, -latest_item_at, -item_count,
    canonical_feed_url
  )
  provisional <- eligible[!duplicated(outlet_id)]
  coverage <- provisional[, .(
    covered_outlet_count = .N,
    covered_outlet_ids = paste(sort(unique(outlet_id)), collapse = " | "),
    covered_outlets = paste(sort(unique(outlet)), collapse = " | ")
  ), by = canonical_feed_url]
  data.table::setorder(
    provisional, canonical_feed_url, -identity_overlap, -score,
    -latest_item_at, outlet
  )
  shared_losers <- provisional[duplicated(canonical_feed_url)]
  canonical <- provisional[!duplicated(canonical_feed_url)]
  canonical <- coverage[canonical, on = "canonical_feed_url"]
  canonical[, selection_status := data.table::fcase(
    override_canonical == TRUE, "manual_canonical",
    override_decision == "approve", "manual_approved",
    covered_outlet_count > 1L, "automatic_shared_feed",
    default = "automatic"
  )]

  outlet_columns <- c(
    "outlet_id", "outlet", "outlet_aliases", "state", "state_abbr",
    "county", "fips", "latitude", "longitude", "homepage", "homepage_host",
    "source_record_count", "source_record_ids", "source_lists"
  )
  feed_columns <- c(
    "canonical_feed_url", "feed_type", "feed_title", "discovery_method",
    "discovery_detail", "scope", "identity_check", "identity_overlap",
    "freshness", "redirect_check", "effective_homepage",
    "latest_item_at", "item_count", "article_link_count", "http_status",
    "checked_at", "score", "selection_status", "covered_outlet_count",
    "covered_outlet_ids", "covered_outlets", "override_decision",
    "override_canonical", "override_note", "override_reviewed_by",
    "override_reviewed_at"
  )
  canonical <- merge(
    reconciled_outlets[, ..outlet_columns],
    canonical[, c("outlet_id", feed_columns), with = FALSE],
    by = "outlet_id",
    all = FALSE,
    sort = FALSE
  )
  canonical[, reconciled_homepage := homepage]
  canonical[
    !is.na(effective_homepage) & nzchar(effective_homepage),
    homepage := effective_homepage
  ]
  canonical[, homepage_host := url_host(homepage)]
  canonical[, effective_homepage := NULL]
  canonical[, outlet_aliases := vapply(seq_len(.N), function(i) {
    aliases <- unlist(strsplit(
      paste(outlet_aliases[[i]], covered_outlets[[i]], sep = " | "),
      "[[:space:]]+[|][[:space:]]+"
    ))
    paste(sort(unique(aliases[nzchar(aliases)])), collapse = " | ")
  }, character(1))]

  review <- all_feeds[eligible_canonical == FALSE]
  review[, review_reason := data.table::fcase(
    override_decision == "keep_noncanonical", "manual_noncanonical",
    scope == "comments", "comments_feed",
    identity_check == "mismatch", "title_identity_mismatch",
    candidate_origin == "discovered" & redirect_check == "different_host" &
      identity_check != "match", "redirect_identity_unconfirmed",
    default = "no_automatic_selection"
  )]
  if (nrow(shared_losers)) {
    shared_losers[, review_reason := "shared_canonical_feed"]
    review <- data.table::rbindlist(
      list(review, shared_losers), use.names = TRUE, fill = TRUE
    )
  }

  data.table::setorder(canonical, state_abbr, outlet)
  data.table::setorder(all_feeds, state_abbr, outlet, -score)
  data.table::setorder(review, state_abbr, outlet, review_reason, -score)
  list(canonical = canonical, all_feeds = all_feeds, review = review)
}

build_canonical_resource <- function(outlets, homepage_checks, supplied,
                                     discovered, overrides = NULL) {
  outlets <- apply_geography_overrides(outlets)
  reconciled <- reconcile_outlets(outlets, homepage_checks)
  audit <- assemble_feed_audit(reconciled$map, supplied, discovered)
  audit <- apply_feed_overrides(audit, overrides)
  selected <- select_canonical_feeds(reconciled$outlets, audit)
  c(list(outlets = reconciled$outlets, audit = audit), selected)
}

format_public_canonical <- function(canonical) {
  canonical <- data.table::copy(canonical)
  canonical[, source_id := "3dlnews"]
  canonical[, fips := normalize_fips(fips)]
  canonical <- add_census_regions(canonical)
  canonical <- add_rucc(canonical)
  data.table::setnames(
    canonical,
    c("canonical_feed_url", "source_lists"),
    c("feed_url", "3dl_source_lists")
  )
  public_columns <- c(
    "source_id", "outlet_id", "outlet", "outlet_aliases", "state",
    "state_abbr", "census_region", "census_division", "county", "fips",
    "rucc_2023", "metro_status",
    "homepage", "feed_url", "feed_type",
    "feed_title", "discovery_method", "freshness", "latest_item_at",
    "checked_at", "source_record_ids", "3dl_source_lists",
    "covered_outlet_count", "covered_outlets", "selection_status"
  )
  canonical[, ..public_columns]
}

write_canonical_resource <- function(resource, output_dir = "output") {
  dir.create(output_dir, recursive = TRUE, showWarnings = FALSE)
  dir.create("data-intermediate", recursive = TRUE, showWarnings = FALSE)
  canonical <- format_public_canonical(resource$canonical)
  paths <- c(
    canonical = file.path(output_dir, "local_rags_rss.csv"),
    outlets = file.path("data-intermediate", "reconciled_outlets.csv"),
    all_feeds = file.path("data-intermediate", "local_rags_rss_all_feeds.csv"),
    review = file.path("data-intermediate", "reconciliation_review.csv"),
    audit = file.path("data-intermediate", "feed_audit.csv")
  )
  data.table::fwrite(resource$outlets, paths[["outlets"]])
  data.table::fwrite(canonical, paths[["canonical"]])
  data.table::fwrite(resource$all_feeds, paths[["all_feeds"]])
  data.table::fwrite(resource$review, paths[["review"]])
  data.table::fwrite(resource$audit, paths[["audit"]])
  paths
}
