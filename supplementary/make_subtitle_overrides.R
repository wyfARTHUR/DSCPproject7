#!/usr/bin/env Rscript
# Builds a match_overrides.tsv that links print-only and digital-only normalized keys whose
# titles differ only by a trailing genre subtitle ("a novel", "a memoir", ...) for the same creator.
# Example: print "lessons in chemistry" + ebook "lessons in chemistry a novel" (bonnie garmus).
# Uses the repository's own work_ids()/work_key(), so the digital key joins the print key's work.
# Usage: Rscript make_subtitle_overrides.R REPO_DIR CATALOG_VARIANTS_PARQUET OUT_TSV
args <- commandArgs(TRUE)
owd <- setwd(args[1]); source('R/common.R'); setwd(owd)
suppressPackageStartupMessages(library(data.table))
cv <- as.data.table(arrow::read_parquet(args[2]))
k <- cv[, .(fmts = paste(sort(unique(format)), collapse = ','), checkouts = sum(checkouts)), by = .(title_norm, creator_norm)]
k[, has_print := grepl('print', fmts)][, has_digital := grepl('ebook|digital_audio', fmts)]
p_only <- k[has_print == TRUE & has_digital == FALSE]
d_only <- k[has_print == FALSE & has_digital == TRUE]
suffixes <- c(' a novel of suspense', ' a novel', ' a memoir', ' a thriller', ' a mystery')
strip <- function(t) { for (s in suffixes) t <- sub(paste0(s, '$'), '', t); t }
p_only[, base := strip(title_norm)]; d_only[, base := strip(title_norm)]
j <- merge(p_only[, .(creator_norm, base, p_title = title_norm, p_co = checkouts)],
           d_only[, .(creator_norm, base, d_title = title_norm, d_co = checkouts)],
           by = c('creator_norm', 'base'))[p_title != d_title]
# a digital key that would join two different print keys is ambiguous: leave it alone
j <- j[, if (.N == 1L) .SD, by = .(creator_norm, d_title)]
ov <- j[, .(title_norm = d_title, creator_norm, work_id = work_ids(work_key(p_title, creator_norm)),
            include = 'TRUE', notes = paste0('genre-subtitle alias of print key: ', p_title))]
if (anyDuplicated(ov[, .(title_norm, creator_norm)])) stop('duplicate override key')
setorder(ov, creator_norm, title_norm)
fwrite(ov, args[3], sep = '\t', quote = 'auto')
cat('override rows:', nrow(ov), ' print works gaining a digital edition:', uniqueN(ov$work_id), '\n')
