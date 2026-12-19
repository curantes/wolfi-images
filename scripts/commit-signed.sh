#!/usr/bin/env bash
# Commit the staged changes on top of HEAD and point a branch at the commit,
# replacing what was on the branch. The commit is made through the GitHub
# API: GitHub signs the commits an app makes there, while commits that a
# workflow makes with git stay unsigned.
#
# HEAD must exist on GitHub. Nothing changes locally.
#
# Usage: GH_TOKEN=<app token> GITHUB_REPOSITORY=<owner/repo> \
#          scripts/commit-signed.sh <branch> < message
set -euo pipefail

BRANCH="${1:?usage: commit-signed.sh <branch> < message}"
API="repos/${GITHUB_REPOSITORY:?}/git"
MESSAGE="$(cat)"
BASE="$(git rev-parse HEAD)"

die() {
  echo "::error::$*" >&2
  exit 1
}
send() { gh api -X "$1" "$API/$2" --input -; }

# One tree entry per staged file; a null sha deletes the file.
ENTRIES='[]'
while IFS= read -r -d '' path; do
  entry="$(git ls-files --stage -- ":(literal)$path")"
  if [ -z "$entry" ]; then
    mode=100644 sha=null
  else
    mode="${entry%% *}"
    sha="$(git cat-file blob ":$path" | base64 -w0 \
      | jq -Rs '{content: ., encoding: "base64"}' | send POST blobs | jq -e .sha)"
  fi
  ENTRIES="$(jq -c --arg path "$path" --arg mode "$mode" --argjson sha "$sha" \
    '. + [{$path, $mode, type: "blob", $sha}]' <<< "$ENTRIES")"
done < <(git diff --cached --name-only --no-renames -z)
[ "$ENTRIES" != '[]' ] || die "Nothing is staged"

TREE="$(jq -n --arg base "$(git rev-parse 'HEAD^{tree}')" --argjson tree "$ENTRIES" \
  '{base_tree: $base, $tree}' | send POST trees | jq -er .sha)"
[ "$TREE" = "$(git write-tree)" ] || die "GitHub's tree $TREE differs from the staged files"

# No author or committer: GitHub only signs commits that don't set them.
COMMIT="$(jq -n --arg message "$MESSAGE" --arg tree "$TREE" --arg base "$BASE" \
  '{$message, $tree, parents: [$base]}' | send POST commits)"
SHA="$(jq -er .sha <<< "$COMMIT")"
jq -e '.verification.verified' <<< "$COMMIT" > /dev/null \
  || die "GitHub didn't sign $SHA: $(jq -r '.verification.reason' <<< "$COMMIT")"

# Move the branch last: GitHub closes an open pull request whose branch has
# no commits of its own.
REFS="$(gh api "$API/matching-refs/heads/$BRANCH")"
if jq -e --arg ref "refs/heads/$BRANCH" 'any(.[]; .ref == $ref)' <<< "$REFS" > /dev/null; then
  jq -n --arg sha "$SHA" '{$sha, force: true}' | send PATCH "refs/heads/$BRANCH" > /dev/null
else
  jq -n --arg ref "refs/heads/$BRANCH" --arg sha "$SHA" '{$ref, $sha}' | send POST refs > /dev/null
fi
echo "$BRANCH is at $SHA"
