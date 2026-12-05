#!/bin/bash
# SIZE GATE: refuse to auto-commit an outsized file, in ANY repo, public or private.
#
# Runs after `git add -A` and before the commit, next to public-gate.sh. Any staged file
# whose staged blob is over the limit is unstaged, recorded in the same per-device
# held-back manifest, and reported. The file stays on disk, untouched.
#
# WHY. On 2026-11-24 a folder moved, its anchored .gitignore rules silently stopped
# matching, and the auto-commit swept in a 217 MB video. GitHub refuses any file over
# 100 MB, so every later push failed. That failure was invisible: the 30 s push timeout
# killed git before GitHub's error came back. 31 commits sat local for 11 days.
# public-gate.sh already stops files over 10 MB, but only in PUBLIC repos. Private repos
# had no net, and those are where large personal files (videos, scans, CAD) live.
#
# WHY UNSTAGE AND NOT FAIL THE COMMIT. Failing the commit would strand the whole
# session's work to protect one file. Unstaging holds back only the culprit, and the
# manifest makes the hold-back impossible to miss. SessionStart prints it on every device
# until the file is gitignored, moved out, or committed by hand (via Git LFS, say).
#
# Limit: 50 MB by default, which is GitHub's own warning threshold, half its hard limit.
# Override per device with CLAUDE_SIZE_GATE_MB. LFS-tracked files stage as small
# pointers, so they pass.
#
# Usage: size-gate.sh <repo-path>   (silent unless it holds something back)

REPO="$1"
[ -n "$REPO" ] && [ -d "$REPO" ] || exit 0
LIMIT_MB="${CLAUDE_SIZE_GATE_MB:-50}"
LIMIT=$((LIMIT_MB * 1048576))

# Added AND modified: a tracked file that grows past the limit fails the push just the same.
mapfile -d '' STAGED < <(git -C "$REPO" diff --staged --name-only --diff-filter=AM -z 2>/dev/null)
[ "${#STAGED[@]}" -gt 0 ] || exit 0

MANIFEST_DIR="$HOME/.claude/state/held-back"
MANIFEST="$MANIFEST_DIR/$(hostname).tsv"

held=()
for f in "${STAGED[@]}"; do
  [ -n "$f" ] || continue
  # The size of what would actually be committed, not of the file on disk.
  sz="$(git -C "$REPO" cat-file -s ":$f" 2>/dev/null || echo 0)"
  [ "$sz" -gt "$LIMIT" ] || continue

  git -C "$REPO" reset -q HEAD -- "$f" 2>/dev/null \
    || git -C "$REPO" rm --cached -q --force -- "$f" 2>/dev/null || true

  why="oversized-$((sz / 1048576))MB"
  mkdir -p "$MANIFEST_DIR"
  # One line per file. It is re-staged and re-held every session until resolved, and
  # appending each time would bury the manifest under duplicates.
  if ! grep -qF "$(printf '\t%s\t%s\t' "$REPO" "$f")" "$MANIFEST" 2>/dev/null; then
    printf '%s\t%s\t%s\t%s\n' "$(date '+%Y-%m-%d')" "$REPO" "$f" "$why" >> "$MANIFEST"
  fi
  held+=("$f  ($why)")
done

[ "${#held[@]}" -gt 0 ] || exit 0

echo "session-end: HELD BACK ${#held[@]} file(s) over ${LIMIT_MB} MB from $(basename "$REPO") — NOT committed, NOT pushed:"
printf '  %s\n' "${held[@]}"
echo "session-end: GitHub rejects files over 100 MB. Gitignore them (check for rules broken by a folder move), move them out, or commit them deliberately with Git LFS."
