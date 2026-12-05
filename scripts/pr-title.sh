#!/usr/bin/env bash
# Pull request titles become the squash-merge commit subject, and the release script
# reads those subjects to decide the next version, so they must be Conventional Commits.
#
# Environment: TITLE — the pull request title.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

types='feat|fix|perf|refactor|revert|docs|chore|ci|test|style|build'
title=${TITLE:-}

if [[ $title =~ ^($types)(\([A-Za-z0-9._/-]+\))?!?:\ [^[:space:]].* ]] || [[ $title =~ ^Revert\ \".+\"$ ]]; then
  notice "PR title is a Conventional Commit."
  exit 0
fi

error "PR title must look like 'type(optional-scope): summary' (types: ${types//|/, }). Got: $title"
summary "### PR title needs a Conventional Commit prefix"
summary ""
summary "The title becomes the commit on \`main\` and decides the next release:"
summary ""
summary "- \`feat: …\` → minor release, \`fix: …\` / \`perf: …\` / \`refactor: …\` / \`revert: …\` → patch release"
summary "- add \`!\` (\`feat!: …\`) for a breaking change → major release"
summary "- \`docs\`, \`chore\`, \`ci\`, \`test\`, \`style\`, \`build\` → no release"
exit 1
