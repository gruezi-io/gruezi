#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

github_repo() {
    local url=$1
    case "$url" in
        git@github.com:*) url=${url#git@github.com:} ;;
        ssh://git@github.com/*) url=${url#ssh://git@github.com/} ;;
        https://github.com/*) url=${url#https://github.com/} ;;
        *) echo "Expected a GitHub.com origin remote." >&2; return 1 ;;
    esac
    url=${url%/}
    url=${url%.git}
    [[ "$url" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] ||
        { echo "Expected a single GitHub owner and repository for origin." >&2; return 1; }
    printf '%s\n' "$url"
}
repo="$(github_repo "$(git remote get-url origin)")"
push_repo="$(github_repo "$(git remote get-url --push --all origin)")"
shopt -s nocasematch
[[ "$repo" == "$push_repo" ]] ||
    { echo "The origin fetch and push URLs must refer to the same GitHub repository." >&2; exit 1; }

develop="$(git ls-remote --exit-code origin refs/heads/develop)"
read -r sha ref <<<"$develop"
[[ "$sha" =~ ^[0-9a-f]{40}$ && "$ref" == refs/heads/develop ]] ||
    { echo "Expected a single commit for origin/develop." >&2; exit 1; }
git fetch --quiet --no-tags --no-write-fetch-head origin "$sha"
bash .github/scripts/ci-ok-status.sh "$repo" "$sha"

runs="repos/$repo/actions/runs"
page="https://github.com/$repo/actions/runs"

# Prefer a successful or active run and retry a completed failure where possible.
# Listing and dispatch are separate requests, so a run GitHub has not listed yet
# can still be dispatched twice. The workflow serializes those runs, and its
# guard refuses a version an earlier run already tagged.
listed="$(gh api --hostname github.com --paginate --slurp -X GET \
    "repos/$repo/actions/workflows/release.yml/runs" \
    -f "head_sha=$sha" -f branch=develop -f event=workflow_dispatch -F per_page=100 |
    jq -c --arg sha "$sha" '
        if (.[0].total_count // 0) > ([.[].workflow_runs[]] | length)
        then error("GitHub did not list every Release run for this commit.") else . end |
        [.[].workflow_runs[] | select(.head_sha == $sha and .head_branch == "develop")]
    ')" || exit 1
earlier="$(jq -r '
    ([.[] | select(.status == "completed" and .conclusion == "success")] | max_by(.id)) //
    ([.[] | select(.status != "completed")] | min_by(.id)) |
    select(. != null) | "\(.id) \(.status)"
' <<<"$listed")"
conclusion=
expected_attempt=1
if [[ -n "$earlier" ]]; then
    read -r id state <<<"$earlier"
    [[ "$id" =~ ^[0-9]+$ && -n "$state" ]] ||
        { echo "Incomplete Release run metadata for $sha." >&2; exit 1; }
    if [[ "$state" == completed ]]; then
        conclusion=success
        echo "Release run for $sha already succeeded: $page/$id"
    else
        echo "Following the Release run under way for $sha: $page/$id"
    fi
else
    # A draft or published release can only be recovered by its owning run.
    tags="$(git ls-remote --tags origin)"
    tag="$(awk -v sha="$sha" '
        $1 == sha && index($2, "refs/tags/") == 1 {
            name = substr($2, 11)
            if (substr(name, length(name) - 2) == "^{}") name = substr(name, 1, length(name) - 3)
            if (name ~ /^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$/) found = name
        }
        END { if (found != "") print found }
    ' <<<"$tags")"
    draft=null
    if [[ -n "$tag" ]]; then
        notes="$(gh api --hostname github.com "repos/$repo/releases/tags/$tag" --jq .body 2>/dev/null)" || notes=
    else
        draft="$(gh api --hostname github.com --paginate --slurp "repos/$repo/releases?per_page=100" |
            jq -cr --arg sha "$sha" '
                [.[][] | select(.draft == true and .target_commitish == $sha)] |
                if length <= 1 then .[0]
                else error("Multiple release drafts target the candidate SHA") end
            ')"
        notes="$(jq -r '.body // ""' <<<"$draft")"
    fi
    owner="$(sed -n "s/^<!-- Release run \([0-9][0-9]*\) at $sha -->$/\1/p" <<<"$notes" | tail -n 1)"
    if [[ "$draft" != null && -z "$owner" ]]; then
        echo "A draft targets $sha without an identifiable Release run. Inspect its release notes." >&2
        exit 1
    fi
    retry="$(jq -r --arg tag "$tag" --arg owner "$owner" '
        [.[] | select(.status == "completed" and
                      (.conclusion | IN("failure", "cancelled", "timed_out")))
             | select(if $owner == "" then $tag == "" else (.id | tostring) == $owner end)] |
        min_by(.id) | select(. != null) | "\(.id) \(.run_attempt) \(.conclusion)"
    ' <<<"$listed")"
    if [[ -n "$retry" ]]; then
        read -r id previous_attempt previous_conclusion <<<"$retry"
        [[ "$id" =~ ^[0-9]+$ && "$previous_attempt" =~ ^[1-9][0-9]*$ ]] ||
            { echo "Incomplete Release attempt metadata for $sha." >&2; exit 1; }
        expected_attempt=$((previous_attempt + 1))
        rerun=(gh run rerun "$id" --repo "github.com/$repo")
        if [[ -n "$tag" || "$previous_conclusion" == failure ]]; then
            rerun+=(--failed)
        fi
        echo "Retrying the original Release run for $sha: $page/$id"
        if ! "${rerun[@]}"; then
            if [[ -n "$tag" ]]; then
                echo "Retry unfinished jobs in the original run ($page/$id) if GitHub still permits it." >&2
            else
                echo "Inspect the original run ($page/$id) and any draft before qualifying a fresh candidate." >&2
            fi
            exit 1
        fi
    elif [[ -n "$tag" ]]; then
        echo "Tag $tag is already at $sha, but no Release run for it succeeded." >&2
        echo "Check the run that published it${owner:+ ($page/$owner)} on GitHub, then run just release again." >&2
        exit 1
    elif [[ -n "$owner" ]]; then
        echo "The draft for $sha belongs to $page/$owner, which cannot be retried from this checkout." >&2
        exit 1
    else
        run="$(gh api --hostname github.com -X POST "repos/$repo/actions/workflows/release.yml/dispatches" \
            -H "X-GitHub-Api-Version: 2026-03-10" -f ref=develop -f "inputs[expected_sha]=$sha")"
        id="$(jq -er '.workflow_run_id | select(type == "number")' <<<"$run")" ||
            { echo "The dispatch returned no run ID. Inspect Actions for $sha before retrying." >&2; exit 1; }
        echo "Release run for $sha: $page/$id"
        # The dispatch returns the run ID before the run can be read.
        for _ in {1..30}; do
            gh api --hostname github.com "$runs/$id" --silent 2>/dev/null && break
            sleep 2
        done
    fi
fi

# GitHub can briefly return 404 for a new run or report the old attempt after
# accepting a retry. Wait for the requested attempt's own conclusion.
if [[ -z "$conclusion" ]]; then
    unread=0
    while (( unread < 30 )); do
        gh run watch "$id" --repo "github.com/$repo" --exit-status || true
        if state="$(gh api --hostname github.com "$runs/$id" \
            --jq '"\(.run_attempt) \(.status) \(.conclusion // "")"' 2>/dev/null)" &&
            read -r attempt status result <<<"$state" &&
            [[ "$attempt" =~ ^[0-9]+$ ]] && (( attempt >= expected_attempt )); then
            unread=0
            if [[ "$status" == completed ]]; then
                conclusion=${result:-unknown}
                break
            fi
            echo "Release run $id is ${status:-unknown}; watching it again." >&2
        else
            unread=$((unread + 1))
        fi
        sleep 2
    done
fi
case "$conclusion" in
    success) ;;
    "")
        echo "Release run $id cannot be read and may still be going: $page/$id" >&2
        echo "Run just release again to follow it." >&2
        exit 1
        ;;
    *)
        echo "Release run $id ended with $conclusion: $page/$id" >&2
        exit 1
        ;;
esac
bash .github/scripts/ci-ok-status.sh "$repo" "$sha"
git push origin "$sha:refs/heads/main"
