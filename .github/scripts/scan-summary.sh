#!/usr/bin/env bash
# Append one Trivy scan result to the GitHub job summary.
# Usage: scan-summary.sh <title> <step-outcome> <report-file>
# The verdict comes from the scan step's outcome, never from the report's content,
# so a scanner error is not mistaken for a clean scan.
set -euo pipefail

title="$1"
outcome="$2"
report="$3"
summary="${GITHUB_STEP_SUMMARY:?GITHUB_STEP_SUMMARY is not set}"

{
  echo "### Trivy: ${title}"
  case "$outcome" in
    success) echo "**Passed**: no fixable CRITICAL/HIGH findings." ;;
    failure)
      if [ -s "$report" ]; then
        echo "**Failed**: fixable CRITICAL/HIGH findings below."
      else
        echo "**Failed**: Trivy produced no report (scanner error). See the step log."
      fi
      ;;
    *) echo "**Not run** (step outcome: ${outcome})." ;;
  esac
  if [ -s "$report" ]; then
    echo '```'
    cat "$report"
    echo '```'
  fi
} >> "$summary"
