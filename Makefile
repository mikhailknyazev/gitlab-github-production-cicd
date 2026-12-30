# Purpose: local shortcuts for the same lifecycle scripts used by both pipelines.
#
#   make cluster.<name>.plan       make a plan, check it, save it with its checksum
#   make cluster.<name>.apply      apply exactly that saved plan
#   make cluster.<name>.bootstrap  install OpenShift GitOps and hand the cluster to Git
#   make cluster.<name>.verify     read what was built, and change nothing
#   make cluster.<name>.destroy    remove the cluster after a typed confirmation, then ask AWS what is left
#   make check                     offline checks; needs no credentials
#
# Common failure: a pipeline job that calls terraform directly "just this once";
# from then on the laptop and the pipeline no longer do the same thing.
SHELL := /usr/bin/env bash
.DEFAULT_GOAL := help

.PHONY: help check
help:
	@sed -n 's/^#   //p' Makefile

# make pastes the name into the command line before any script can check it. The single quotes,
# and the escaping of a quote inside the name, hand it to run.sh as one plain word.
cluster.%:
	@scripts/run.sh '$(subst ','\'',$*)'

check:
	@scripts/check.sh
