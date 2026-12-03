#!/usr/bin/env Rscript
# Builds a small simulated run (same files and bundle layout as the real merge/fit outputs)
# so supp_checks.R can be smoke-tested without the real data. Ebooks get longer half-lives.
# Usage: Rscript make_fake_run.R REPO_DIR OUT_DIR
args <- commandArgs(TRUE)
repo <- normalizePath(args[1]); outdir <- args[2]
owd <- setwd(repo)
source('R/common.R'); source('R/models.R'); source('chtc/bundle.R')
cfg <- jsonlite::fromJSON('config/analysis.json')
setwd(owd)
suppressPackageStartupMessages(library(data.table))
set.seed(1)
dir.create(outdir, recursive = TRUE, showWarnings = FALSE)
root <- file.path(outdir, 'root'); dir.create(root, showWarnings = FALSE)
months <- seq.int(month_number(cfg$start_month), month_number(cfg$end_month))
months <- months[!month_label(months) %in% cfg$exclude_months]
totals <- CJ(format = c('print', 'ebook', 'digital_audio'), month_index = months)
totals[, period := month_label(month_index)]
totals[, format_total := round(fcase(format == 'print', 4e5 - 1000 * (month_index - min(month_index)),
                                     format == 'ebook', 5e4 + 1500 * (month_index - min(month_index)),
                                     default = 3e4 + 1200 * (month_index - min(month_index))))]
totals[, source_rows := 1000L]
W <- 600L
works <- data.table(i = seq_len(W))
works[, release := sample(c(rep(min(months), 100), sample(months[months < max(months) - 40], W - 100, TRUE)), W)]
works[, `:=`(title_norm = paste('fake title', i), creator_norm = paste('author', i))]
works[1, `:=`(title_norm = 'lessons in chemistry', creator_norm = 'bonnie garmus', release = month_number('2022-04'))]
works[, work_id := work_ids(work_key(title_norm, creator_norm))]
rows <- rbindlist(lapply(seq_len(W), function(k) {
  w <- works[k]
  fm <- c('print', if (k == 1L || runif(1) < 0.8) 'ebook', if (runif(1) < 0.5) 'digital_audio')
  rbindlist(lapply(fm, function(f) {
    lag <- if (f == 'print') 0L else sample(-1:2, 1)
    if (w$release == min(months)) lag <- 0L
    m <- months[months >= w$release + lag]
    hl <- if (f == 'print') 6 else if (f == 'ebook') 9 else 8
    peak <- runif(1, 5, 80)
    lam <- peak * exp(-log(2) / hl * (m - min(m))) + 0.3
    data.table(work_id = w$work_id, format = f, month_index = m, checkouts = rpois(length(m), lam))
  }))
}))
rows <- rows[checkouts > 0]
rows <- merge(rows, totals[, .(format, month_index, period, format_total)], by = c('format', 'month_index'))
ids <- sort(unique(works$work_id))
shards <- data.table(work_id = ids, shard = vapply(ids, function(id)
  as.integer(strtoi(substr(digest::digest(id, algo = 'sha256', serialize = FALSE), 1, 7), 16L) %% cfg$n_shards + 1L), integer(1)))
rows <- merge(rows, shards, by = 'work_id')
years <- seq.int(as.integer(substr(cfg$start_month, 1, 4)), as.integer(substr(cfg$end_month, 1, 4)))
for (s in seq_len(cfg$n_shards)) for (y in years) {
  write_pq(rows[shard == s & substr(period, 1, 4) == y, .(work_id, format, period, month_index, checkouts, format_total)],
           file.path(root, 'run/shards', sprintf('%04d', s), paste0(y, '.parquet')))
}
write_pq(totals[, .(format, period, month_index, format_total, source_rows)], file.path(root, 'run/format_month_totals.parquet'))
ew <- rows[, .(formats = paste(sort(unique(format)), collapse = ', '), total_checkouts = sum(checkouts)), by = work_id]
ew <- merge(ew, works[, .(work_id, display_title = title_norm, display_creator = creator_norm)], by = 'work_id')
ew <- ew[grepl('print', formats) & grepl('ebook|digital_audio', formats)]
ew[, `:=`(title_examples = display_title, creator_examples = display_creator, normalized_keys = 1L, manual_override = FALSE)]
write_pq(ew, file.path(root, 'run/matching/eligible_works.parquet'))
write_tsv(shards, file.path(root, 'run/matching/work_shards.tsv'))
pack_bundle(file.path(outdir, 'matching-bundle.rds'), root, c('run/matching', 'run/format_month_totals.parquet'))
for (s in seq_len(cfg$n_shards)) pack_bundle(file.path(outdir, sprintf('shard-%04d-input.rds', s)), root,
                                             c(sprintf('run/shards/%04d', s), 'run/format_month_totals.parquet'))
# fits exactly as 03_fit_shard.R does
d <- rows[work_id %in% ew$work_id, .(work_id, format, period, month_index, checkouts, format_total)]
d <- complete_zero_months(d, totals)
d[, share := checkouts / format_total]
fits <- rbindlist(lapply(c('main', 'omit_pandemic'), function(sc) {
  x <- if (sc == 'omit_pandemic') d[period < cfg$pandemic_start | period > cfg$pandemic_end] else d
  m <- x[, fit_decay(month_index, share, cfg), by = .(work_id, format)]
  m[, `:=`(scenario = sc, shard = 1L, matching_method = matching_method())]
}))
write_pq(fits, file.path(outdir, 'all_fits.parquet'))
print(fits[, .N, by = .(scenario, format, status)][order(scenario, format)])
cat('fake run ready\n')
