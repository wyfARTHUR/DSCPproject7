#!/usr/bin/env Rscript
# Why are post-peak R^2 values around 0.5-0.6? Separates count noise from model shape.
# For every decaying series (main scenario, same zero-filling and fit as 03_fit_shard.R):
#   r2            the pipeline's R^2 (single exponential, amplitude free, on share / peak share)
#   r2_ceiling    expected R^2 if the exponential were exactly right and only Poisson count noise remained
#   r2_floor      exponential plus a constant floor:  A exp(b t) + c,  A, c >= 0
#   r2_power      power-law decay:                    A (1 + t)^(-k)
# Usage: Rscript r2_diagnostics.R PROJECT_CODE_DIR BUNDLE_DIR OUT_DIR SHARDS(comma list)
args <- commandArgs(TRUE)
proj <- normalizePath(args[1]); bundles <- normalizePath(args[2]); out <- args[3]
shards <- as.integer(strsplit(args[4], ',')[[1]])
owd <- setwd(proj); source('R/common.R'); source('R/models.R'); source('chtc/bundle.R')
cfg <- jsonlite::fromJSON('config/analysis.json'); setwd(owd)
suppressPackageStartupMessages(library(data.table))
dir.create(out, recursive = TRUE, showWarnings = FALSE)
years <- seq.int(as.integer(substr(cfg$start_month, 1, 4)), as.integer(substr(cfg$end_month, 1, 4)))
unp <- file.path(out, 'unpacked')

r2 <- function(y, f) 1 - sum((y - f)^2) / sum((y - mean(y))^2)
fit_floor <- function(t, y) {
  best <- -Inf
  for (b in c(seq(-1, -0.01, by = 0.01), -0.005, -0.002)) {
    z <- exp(b * t); X <- cbind(z, 1)
    co <- tryCatch(solve(crossprod(X), crossprod(X, y)), error = function(e) c(NA, NA))
    if (anyNA(co) || co[2] < 0) co <- c(sum(y * z) / sum(z * z), 0)
    if (co[1] < 0) co <- c(0, mean(y))
    best <- max(best, r2(y, X %*% co))
  }
  best
}
fit_power <- function(t, y) {
  best <- -Inf
  for (k in seq(0.05, 6, by = 0.05)) {
    z <- (1 + t)^(-k); a <- sum(y * z) / sum(z * z)
    best <- max(best, r2(y, a * z))
  }
  best
}

rows <- list(); resid <- list()
for (s in shards) {
  unpack_bundle(file.path(bundles, sprintf('shard-%04d-input.rds', s)), unp)
  x <- rbindlist(lapply(years, function(y) read_pq(file.path(unp, 'run/shards', sprintf('%04d', s), paste0(y, '.parquet')))))
  x <- complete_zero_months(x[format_total > 0], read_pq(file.path(unp, 'run/format_month_totals.parquet')))
  x[, share := checkouts / format_total]
  setorder(x, work_id, format, month_index)
  res <- x[, {
    fd <- fit_decay(month_index, share, cfg)
    if (fd$status != 'decaying') NULL else {
      pk <- which.max(share); idx <- pk:.N
      t <- month_index[idx] - month_index[pk]; y <- share[idx] / share[pk]
      z <- exp(fd$beta * t); a <- sum(y * z) / sum(z * z); f <- a * z
      ok <- format_total[idx] >= 0.01 * format_total[pk]   # drop closure months (print total 43-88 in 2020-04..07)
      v <- f[ok] * format_total[pk] / (format_total[idx][ok] * checkouts[pk])   # Poisson variance of y_t under the fit
      sig <- sum((f[ok] - mean(f[ok]))^2)
      # half-drop months: from the raw single-month peak, and from a 3-month smoothed peak
      L <- length(y); m3 <- if (L >= 3) (y[1:(L-2)] + y[2:(L-1)] + y[3:L]) / 3 else numeric()
      hd_raw <- { h <- which(m3[-1] <= 0.5)[1]; if (is.na(h)) NA_real_ else as.numeric(t[h + 1L]) }
      sm <- stats::filter(share, rep(1/3, 3), sides = 2); sm[is.na(sm)] <- share[is.na(sm)]
      sp <- which.max(sm); after <- which(seq_along(sm) > sp & sm <= sm[sp] / 2)[1]
      hd_smooth <- if (is.na(after)) NA_real_ else as.numeric(month_index[after] - month_index[sp])
      list(peak_checkouts = checkouts[pk], first_month = month_index[1L], n_months = length(y),
           r2 = fd$r_squared, r2_check = r2(y, f),
           r2_ceiling = sig / (sig + sum(v)), r2_floor = fit_floor(t, y), r2_power = fit_power(t, y),
           half_life = fd$half_life, spike = y[1] / mean(y[2:3]), hd_raw = hd_raw, hd_smooth = hd_smooth,
           t = list(t[t <= 36]), e = list((y - f)[t <= 36]))
    }
  }, by = .(work_id, format)]
  resid[[length(resid) + 1L]] <- res[, .(t = unlist(t), e = unlist(e), peak_checkouts = rep(peak_checkouts, lengths(t))), by = .(work_id, format)]
  rows[[length(rows) + 1L]] <- res[, !c('t', 'e')]
  unlink(file.path(unp, 'run/shards'), recursive = TRUE)
  message('shard ', s, ': ', nrow(res), ' decaying series')
}
d <- rbindlist(rows); rs <- rbindlist(resid)
cat('max |r2 - recomputed r2| =', max(abs(d$r2 - d$r2_check)), '\n')
d[, bin := cut(peak_checkouts, c(0, 2, 5, 10, 25, 50, Inf), labels = c('1-2', '3-5', '6-10', '11-25', '26-50', '51+'))]
by_bin <- d[, .(series = .N, median_r2 = median(r2), median_ceiling = median(r2_ceiling),
                median_r2_floor = median(r2_floor), median_r2_power = median(r2_power),
                median_half_life = median(half_life)), keyby = .(format, bin)]
overall <- d[, .(series = .N, median_r2 = median(r2), median_ceiling = median(r2_ceiling),
                 median_r2_floor = median(r2_floor), median_r2_power = median(r2_power),
                 share_r2_ge_0.8 = mean(r2 >= 0.8)), keyby = format]
mix <- d[, .(share_of_series = .N / nrow(d)), keyby = bin]
rs[, popular := peak_checkouts >= 10]
res_t <- rs[, .(mean_residual = mean(e), n = .N), keyby = .(popular, format, t)]
fwrite(by_bin, file.path(out, 'r2_by_peak_bin.tsv'), sep = '\t')
fwrite(overall, file.path(out, 'r2_overall.tsv'), sep = '\t')
fwrite(mix, file.path(out, 'peak_bin_mix.tsv'), sep = '\t')
fwrite(res_t, file.path(out, 'residual_by_month.tsv'), sep = '\t')
unlink(unp, recursive = TRUE)
print(overall); print(mix); print(by_bin)
# popular new releases: does the print peak spike drive "digital fades more slowly"?
w <- dcast(d, work_id ~ format, value.var = c('first_month', 'peak_checkouts', 'hd_raw', 'hd_smooth', 'spike'))
start_m <- month_number(cfg$start_month)
cmp <- rbindlist(lapply(c('ebook', 'digital_audio'), function(dg) {
  fp <- w[['first_month_print']]; fd <- w[[paste0('first_month_', dg)]]
  pp <- w[['peak_checkouts_print']]; pd <- w[[paste0('peak_checkouts_', dg)]]
  keep <- !is.na(fp) & !is.na(fd) & fp >= start_m + 6 & abs(fd - fp) <= 3 & pp >= 10 & pd >= 10
  x <- w[keep]
  one <- function(a, b) { ok <- !is.na(a) & !is.na(b) & a != b; c(n = sum(ok), share_digital_longer = mean(b[ok] > a[ok])) }
  r <- one(x[['hd_raw_print']], x[[paste0('hd_raw_', dg)]]); sm <- one(x[['hd_smooth_print']], x[[paste0('hd_smooth_', dg)]])
  data.table(digital = dg, works = nrow(x),
             median_spike_print = median(x[['spike_print']], na.rm = TRUE), median_spike_digital = median(x[[paste0('spike_', dg)]], na.rm = TRUE),
             raw_median_print = median(x[['hd_raw_print']], na.rm = TRUE), raw_median_digital = median(x[[paste0('hd_raw_', dg)]], na.rm = TRUE),
             raw_share_digital_longer = r[['share_digital_longer']], raw_pairs = r[['n']],
             smooth_median_print = median(x[['hd_smooth_print']], na.rm = TRUE), smooth_median_digital = median(x[[paste0('hd_smooth_', dg)]], na.rm = TRUE),
             smooth_share_digital_longer = sm[['share_digital_longer']], smooth_pairs = sm[['n']])
}))
fwrite(cmp, file.path(out, 'popular_new_spike_check.tsv'), sep = '\t')
print(cmp)
print(dcast(res_t[popular == TRUE & t %in% c(0, 1, 2, 3, 6, 12, 18, 24, 36)], t ~ format, value.var = 'mean_residual'))
