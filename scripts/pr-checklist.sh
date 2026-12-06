#!/usr/bin/env bash
# Fails a pull request while its description has unticked task-list items ("- [ ]"), so the
# checklist in a repository's pull request template (tests run, app checked by hand, docs
# updated...) is done before merging. Put optional items in plain bullets, not checkboxes.
# Items inside HTML comments don't count. Dependabot's and apps' pull requests are skipped.
#
# Environment:
#   BODY         the pull request description
#   AUTHOR       the author's login
#   AUTHOR_TYPE  the author's account type ("Bot" for apps)
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if [[ ${AUTHOR_TYPE:-} == Bot || ${AUTHOR:-} == "dependabot[bot]" ]]; then
  notice "Skipping the checklist: ${AUTHOR:-a bot} opened this pull request."
  exit 0
fi

body=$(perl -0pe 's/<!--.*?-->//gs' <<<"${BODY:-}")
done_count=$(grep -cE '^[[:space:]]*[-*+] \[[xX]\]' <<<"$body" || true)
mapfile -t open < <(grep -E '^[[:space:]]*[-*+] \[ \]' <<<"$body" | sed -E 's/^[[:space:]]*[-*+] \[ \][[:space:]]*//')

if ((${#open[@]})); then
  for item in "${open[@]}"; do printf '::error title=Unticked checklist item::%s\n' "$item"; done
  summary "**Checklist:** ${#open[@]} item(s) still unticked in the pull request description."
  die "Tick every checklist item in the pull request description (or move optional ones out of the checklist). This check re-runs when the description is edited."
fi
log "Checklist complete ($done_count item(s) ticked)."
