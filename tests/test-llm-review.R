invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

fixture <- data.table::data.table(
  review_key = "outlet::feed", outlet = "Example News", state_abbr = "CO",
  homepage = "https://example.com", homepage_canonical_url = NA_character_,
  live_homepage_title = "Example News", homepage_description = "Local news",
  canonical_feed_url = "https://example.com/feed/",
  live_feed_title = "Example News", recent_item_titles = "Council meets",
  discovery_method = "autodiscovery",
  review_reason = "title_identity_mismatch"
)
prompt <- format_llm_review_prompt(fixture)
stopifnot(
  inherits(llm_review_schema(), "ellmer::TypeObject"),
  grepl("A section feed is valid", llm_review_system_prompt(), fixed = TRUE),
  grepl("Example News", prompt, fixed = TRUE),
  identical(llm_evidence_hash(fixture), llm_evidence_hash(fixture))
)

llm_fixture <- data.table::data.table(
  review_key = c("a::1", "a::2", "b::3"), outlet_id = c("a", "a", "b"),
  feed_url = c("1", "2", "3"), model = llm_review_model,
  prompt_version = llm_review_prompt_version,
  decision = "approve", confidence = "high", reason = "valid",
  reviewed_at = "2026-08-26"
)
workbench_fixture <- data.table::data.table(
  review_key = c("a::1", "a::2", "b::3"), score = c(10, 20, 30),
  identity_overlap = 1, latest_item_at = "2026-08-26", item_count = 10
)
override_fixture <- high_confidence_approval_overrides(
  llm_fixture, workbench_fixture,
  canonical = data.table::data.table(outlet_id = "b")
)
stopifnot(
  override_fixture[outlet_id == "a" & feed_url == "2", canonical],
  !override_fixture[outlet_id == "a" & feed_url == "1", canonical],
  !override_fixture[outlet_id == "b", canonical]
)
message("PASS: reproducible LLM review schema and prompt")
