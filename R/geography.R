census_state_regions <- function(path = "config/census_state_regions.csv") {
  regions <- data.table::fread(path)
  required <- c("state_abbr", "census_region", "census_division")
  stopifnot(all(required %in% names(regions)))
  regions <- regions[, required, with = FALSE]
  stopifnot(
    nrow(regions) == 51L,
    !anyDuplicated(regions$state_abbr),
    all(nzchar(regions$census_region)),
    all(nzchar(regions$census_division))
  )
  regions
}

add_census_regions <- function(canonical,
                               path = "config/census_state_regions.csv") {
  regions <- census_state_regions(path)
  state_index <- match(canonical$state_abbr, regions$state_abbr)
  if (anyNA(state_index)) {
    stop(
      "Missing Census region classification for state(s): ",
      paste(unique(canonical$state_abbr[is.na(state_index)]), collapse = ", ")
    )
  }
  canonical[["census_region"]] <- regions$census_region[state_index]
  canonical[["census_division"]] <- regions$census_division[state_index]
  canonical
}

apply_geography_overrides <- function(
    outlets,
    path = "config/geography_overrides.csv") {
  outlets <- data.table::copy(outlets)
  overrides <- data.table::fread(path, colClasses = "character")
  required <- c(
    "source_record_id", "county", "fips", "evidence_url",
    "evidence_note", "checked_at"
  )
  stopifnot(
    all(required %in% names(overrides)),
    !anyDuplicated(overrides$source_record_id),
    all(nzchar(overrides$county)),
    all(grepl("^[0-9]{5}$", overrides$fips)),
    all(grepl("^https?://", overrides$evidence_url))
  )
  outlet_index <- match(overrides$source_record_id, outlets$source_record_id)
  if (anyNA(outlet_index)) {
    stop(
      "Geography override references unknown source record(s): ",
      paste(overrides$source_record_id[is.na(outlet_index)], collapse = ", ")
    )
  }
  outlets$county[outlet_index] <- overrides$county
  outlets$fips[outlet_index] <- overrides$fips
  outlets
}

rucc_counties <- function(path = "config/rucc_2023.csv") {
  rucc <- data.table::fread(path, colClasses = "character")
  required <- c("fips", "state_abbr", "county_name", "rucc_2023", "metro_status")
  stopifnot(all(required %in% names(rucc)))
  rucc <- rucc[, required, with = FALSE]
  rucc[, fips := normalize_fips(fips)]
  rucc[!nzchar(rucc_2023), rucc_2023 := NA_character_]
  rucc[!nzchar(metro_status), metro_status := NA_character_]
  stopifnot(
    !anyDuplicated(rucc$fips),
    all(is.na(rucc$rucc_2023) | rucc$rucc_2023 %in% as.character(1:9)),
    all(is.na(rucc$metro_status) |
      rucc$metro_status %in% c("Metro", "Nonmetro"))
  )
  rucc
}

add_rucc <- function(canonical,
                     path = "config/rucc_2023.csv",
                     ct_overrides_path = "config/ct_rucc_overrides.csv") {
  canonical <- data.table::copy(canonical)
  rucc <- rucc_counties(path)
  rucc_fips <- normalize_fips(canonical$fips)
  rucc_index <- match(rucc_fips, rucc$fips)

  needs_ct_override <- canonical$state_abbr == "CT" &
    !is.na(rucc_fips) & is.na(rucc_index)
  if (any(needs_ct_override)) {
    overrides <- data.table::fread(ct_overrides_path, colClasses = "character")
    required <- c("outlet_id", "rucc_fips", "planning_region")
    stopifnot(
      all(required %in% names(overrides)),
      !anyDuplicated(overrides$outlet_id)
    )
    override_rucc_index <- match(
      normalize_fips(overrides$rucc_fips),
      rucc$fips
    )
    stopifnot(
      !anyNA(override_rucc_index),
      all(rucc$state_abbr[override_rucc_index] == "CT"),
      all(overrides$planning_region == rucc$county_name[override_rucc_index])
    )
    override_index <- match(
      canonical$outlet_id[needs_ct_override],
      overrides$outlet_id
    )
    if (anyNA(override_index)) {
      stop(
        "Missing Connecticut RUCC override for outlet(s): ",
        paste(
          canonical$outlet_id[needs_ct_override][is.na(override_index)],
          collapse = ", "
        )
      )
    }
    rucc_fips[needs_ct_override] <- normalize_fips(
      overrides$rucc_fips[override_index]
    )
    rucc_index <- match(rucc_fips, rucc$fips)
  }

  classified <- !is.na(canonical$fips)
  if (any(classified & is.na(rucc_index))) {
    stop(
      "Missing 2023 RUCC classification for FIPS code(s): ",
      paste(unique(canonical$fips[classified & is.na(rucc_index)]), collapse = ", ")
    )
  }
  canonical[["rucc_2023"]] <- rucc$rucc_2023[rucc_index]
  canonical[["metro_status"]] <- rucc$metro_status[rucc_index]
  canonical
}

normalize_fips <- function(fips) {
  fips <- trimws(as.character(fips))
  fips[is.na(fips) | !nzchar(fips)] <- NA_character_
  short <- !is.na(fips) & nchar(fips) < 5L & grepl("^[0-9]+$", fips)
  fips[short] <- formatC(as.integer(fips[short]), width = 5L, flag = "0")
  fips
}
