#!/bin/bash
# Runs supp_checks.R inside the DSCP container on an execute node.
set -euo pipefail
mkdir -p code && tar -xzf code.tar.gz -C code
export DSCP_CPUS="${DSCP_CPUS:-4}" OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
Rscript --vanilla supp_checks.R code/project . all_fits.parquet supp_out
rm -rf unpacked code
