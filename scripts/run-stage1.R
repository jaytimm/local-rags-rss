args <- commandArgs(trailingOnly = TRUE)

invisible(lapply(list.files("R", pattern = "[.]R$", full.names = TRUE), source))

registry <- read_source_registry()
source_row <- registry[source_id == "3dlnews" & status == "ready"]
input <- if (length(args)) args[[1L]] else download_source(source_row)

stage1 <- check_stage1(ingest_3dlnews(input))
paths <- write_stage1(stage1)

cat(sprintf(
  "Wrote %s newspaper source records and %s supplied feed candidates.\n",
  nrow(stage1$outlets),
  nrow(stage1$feeds)
))
cat(paste(paths, collapse = "\n"), "\n")
