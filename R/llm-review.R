llm_review_model <- "gpt-5-mini-2025-08-07"
llm_review_prompt_version <- "local-rags-review-v1"

llm_review_schema <- function() {
  ellmer::type_object(
    "A review decision for one newspaper-to-feed mapping.",
    decision = ellmer::type_enum(
      c("approve", "reject", "uncertain"),
      "Approve only when the feed belongs to the named outlet or a clear successor, edition, or publisher feed that covers it."
    ),
    relationship = ellmer::type_enum(
      c(
        "same_outlet", "renamed_or_successor", "publisher_section_or_edition",
        "unrelated", "insufficient_evidence"
      ),
      "The relationship between the named 3DL outlet and the current feed."
    ),
    confidence = ellmer::type_enum(
      c("high", "medium", "low"),
      "Confidence based only on the supplied public metadata."
    ),
    reason = ellmer::type_string(
      "One concise sentence explaining the decision."
    ),
    evidence = ellmer::type_string(
      "The strongest concrete title, domain, description, or recent-item evidence."
    )
  )
}

llm_review_system_prompt <- function() {
  paste(
    "You review mappings from historical US newspaper records to current publisher RSS feeds.",
    "A section feed is valid. A renamed outlet, successor publication, local edition, or publisher feed is valid when the evidence shows that it covers the named outlet.",
    "Reject domain hijacks, parked domains, spam, unrelated organizations, unrelated publications, and feeds that merely share a city or publisher without covering the named outlet.",
    "Use uncertain whenever the supplied metadata cannot establish the relationship.",
    "Do not infer facts beyond the supplied metadata. Do not require an exact title match."
  )
}

prompt_value <- function(value) {
  value <- as.character(value)
  if (!length(value) || is.na(value) || !nzchar(trimws(value))) "[missing]" else value
}

format_llm_review_prompt <- function(row) {
  stopifnot(nrow(row) == 1L)
  paste0(
    "Review this newspaper/feed mapping.\n\n",
    "3DL outlet: ", prompt_value(row$outlet), "\n",
    "State: ", prompt_value(row$state_abbr), "\n",
    "Recorded homepage: ", prompt_value(row$homepage), "\n",
    "Current homepage canonical URL: ", prompt_value(row$homepage_canonical_url), "\n",
    "Current homepage title: ", prompt_value(row$live_homepage_title), "\n",
    "Current homepage description: ", prompt_value(row$homepage_description), "\n",
    "Feed URL: ", prompt_value(row$canonical_feed_url), "\n",
    "Validated feed title: ", prompt_value(row$live_feed_title), "\n",
    "Recent RSS item titles: ", prompt_value(row$recent_item_titles), "\n",
    "Discovery method: ", prompt_value(row$discovery_method), "\n",
    "Existing review reason: ", prompt_value(row$review_reason), "\n"
  )
}

llm_evidence_hash <- function(row) {
  digest::digest(
    list(
      prompt_version = llm_review_prompt_version,
      prompt = format_llm_review_prompt(row)
    ),
    algo = "sha256",
    serialize = TRUE
  )
}

prepare_llm_review_inputs <- function(workbench) {
  inputs <- data.table::copy(workbench[
    review_reason != "shared_canonical_feed"
  ])
  inputs[, evidence_hash := vapply(
    seq_len(.N), function(i) llm_evidence_hash(inputs[i]), character(1)
  )]
  inputs[, prompt := vapply(
    seq_len(.N), function(i) format_llm_review_prompt(inputs[i]), character(1)
  )]
  inputs[, `:=`(
    model = llm_review_model,
    prompt_version = llm_review_prompt_version
  )]
  inputs
}

run_llm_review <- function(
    workbench,
    output_path = "data-intermediate/llm_review.csv",
    model = llm_review_model,
    limit = Inf,
    batch_size = 50L,
    max_active = 10L,
    rpm = 500L,
    max_retries = 3L) {
  if (!nzchar(Sys.getenv("OPENAI_API_KEY"))) {
    stop("OPENAI_API_KEY is not available in the R environment.")
  }
  inputs <- prepare_llm_review_inputs(workbench)
  inputs[, model := model]
  existing <- if (file.exists(output_path)) {
    data.table::fread(output_path)
  } else {
    data.table::data.table()
  }
  completed <- if (nrow(existing)) {
    paste(existing$review_key, existing$model, existing$prompt_version,
          existing$evidence_hash, sep = "::")
  } else character()
  input_key <- paste(
    inputs$review_key, inputs$model, inputs$prompt_version,
    inputs$evidence_hash, sep = "::"
  )
  pending <- inputs[!input_key %in% completed]
  if (is.finite(limit)) pending <- head(pending, as.integer(limit))
  batches <- split(seq_len(nrow(pending)), ceiling(seq_len(nrow(pending)) / batch_size))
  progress_message(
    "LLM review: %d requested; %d current results; %d pending in %d batches",
    nrow(inputs), sum(input_key %in% completed), nrow(pending), length(batches)
  )
  if (!nrow(pending)) return(existing)

  chat <- ellmer::chat_openai(
    system_prompt = llm_review_system_prompt(), model = model, echo = "none"
  )
  schema <- llm_review_schema()
  for (i in seq_along(batches)) {
    rows <- batches[[i]]
    current <- pending[rows]
    result <- NULL
    for (attempt in seq_len(as.integer(max_retries) + 1L)) {
      result <- tryCatch(
        ellmer::parallel_chat_structured(
          chat = chat,
          prompts = as.list(current$prompt),
          type = schema,
          include_tokens = TRUE,
          include_cost = TRUE,
          max_active = as.integer(max_active),
          rpm = as.integer(rpm),
          on_error = "stop"
        ),
        error = identity
      )
      if (!inherits(result, "error")) break
      if (attempt > max_retries) stop(result)
      wait_seconds <- min(2 ^ attempt, 30)
      progress_message(
        "LLM review batch %d/%d attempt %d failed; retrying in %d seconds (%s)",
        i, length(batches), attempt, wait_seconds, conditionMessage(result)
      )
      Sys.sleep(wait_seconds)
    }
    result <- data.table::as.data.table(result)
    if (nrow(result) != nrow(current)) {
      stop("ellmer returned a different number of results than prompts.")
    }
    result <- cbind(
      current[, .(
        review_key, outlet_id, outlet, state_abbr,
        feed_url = canonical_feed_url, review_reason,
        model, prompt_version, evidence_hash
      )],
      result
    )
    result[, reviewed_at := as.POSIXct(Sys.time(), tz = "UTC")]
    append <- file.exists(output_path) && file.info(output_path)$size > 0L
    data.table::fwrite(result, output_path, append = append, col.names = !append)
    progress_message(
      "LLM review batch %d/%d saved (%d rows)",
      i, length(batches), nrow(result)
    )
  }
  results <- data.table::fread(output_path)
  results[!duplicated(
    paste(review_key, model, prompt_version, evidence_hash, sep = "::"),
    fromLast = TRUE
  )]
}

high_confidence_approval_overrides <- function(
    llm_results, workbench, canonical, existing_overrides = NULL) {
  approvals <- data.table::copy(llm_results[
    model == llm_review_model &
      prompt_version == llm_review_prompt_version &
      decision == "approve" & confidence == "high"
  ])
  evidence <- workbench[, .(
    review_key, score, identity_overlap, latest_item_at, item_count
  )]
  approvals <- evidence[approvals, on = "review_key"]
  data.table::setorder(
    approvals, outlet_id, -score, -identity_overlap,
    -latest_item_at, -item_count, feed_url
  )
  approvals[, canonical :=
    !outlet_id %in% canonical$outlet_id & !duplicated(outlet_id)]
  additions <- approvals[, .(
    outlet_id, feed_url, decision = "approve", canonical,
    note = paste0("LLM high-confidence approval: ", reason),
    reviewed_by = paste("ellmer", model, prompt_version, sep = ":"),
    reviewed_at = data.table::as.IDate(reviewed_at)
  )]

  if (is.null(existing_overrides) || !nrow(existing_overrides)) return(additions)
  existing_overrides <- data.table::copy(existing_overrides)
  existing_keys <- paste(existing_overrides$outlet_id, existing_overrides$feed_url)
  additions <- additions[!paste(outlet_id, feed_url) %in% existing_keys]
  data.table::rbindlist(
    list(existing_overrides, additions), use.names = TRUE, fill = TRUE
  )
}
