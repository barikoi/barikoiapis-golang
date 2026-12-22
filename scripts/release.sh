#!/usr/bin/env sh
# Called by the release job after CI passes on main. Never run locally.
set -eu

repo=barikoi/barikoiapis-golang
if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${GITHUB_EVENT_NAME:-}" != push ] ||
   [ "${GITHUB_REF:-}" != refs/heads/main ] || [ "${GITHUB_REPOSITORY:-}" != "$repo" ]; then
  echo "Release publishing requires a push to main in $repo via GitHub Actions" >&2
  exit 1
fi

cd "$(dirname "$0")/.."
tested_sha=$(git rev-parse HEAD)
[ "$tested_sha" = "$GITHUB_SHA" ] || { echo 'Checkout does not match the CI commit' >&2; exit 1; }

version=$(awk '/^## \[/ { sub(/^## \[/, ""); sub(/\].*$/, ""); print; exit }' CHANGELOG.md)
semver='(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)'
if ! printf '%s\n' "$version" | grep -Eq "^$semver\$"; then
  echo 'The top changelog section must name a stable major.minor.patch version' >&2
  exit 1
fi
tag="v$version"

published=$(gh api --paginate "repos/$repo/releases?per_page=100" \
  --jq '.[] | select(.draft == false and .prerelease == false) | .tag_name')
latest=$(printf '%s\n' "$published" | grep -E "^v$semver\$" | sort -V | tail -n 1)
if [ -n "$latest" ] && { [ "$tag" = "$latest" ] ||
    [ "$(printf '%s\n' "$latest" "$tag" | sort -V | tail -n 1)" != "$tag" ]; }; then
  echo "Skipping $tag: latest published stable release is $latest"
  exit 0
fi

notes=$(awk -v heading="## [$version]" '
  /^## / && found { exit }
  index($0, heading) == 1 { found = 1; next }
  found { print }
' CHANGELOG.md)
[ -n "$notes" ] || { echo "Changelog section [$version] is empty" >&2; exit 1; }

main_ref=$(git ls-remote --exit-code origin refs/heads/main)
main_sha=$(printf '%s\n' "$main_ref" | awk 'NR == 1 { print $1 }')
if [ "$main_sha" != "$tested_sha" ]; then
  echo 'Skipping release: main has advanced since this CI run'
  exit 0
fi

# Reuse a tag left by a partial run only when it points to this exact commit.
ref="refs/tags/$tag"
tag_refs=$(git ls-remote origin "$ref" "$ref^{}")
tag_sha=$(printf '%s\n' "$tag_refs" | awk -v ref="$ref" '
  $2 == ref { direct = $1 }
  $2 == ref "^{}" { peeled = $1 }
  END { print peeled != "" ? peeled : direct }
')
if [ -z "$tag_sha" ]; then
  gh api --method POST "repos/$repo/git/refs" -f "ref=$ref" -f "sha=$tested_sha" --silent
elif [ "$tag_sha" != "$tested_sha" ]; then
  echo "Tag $tag already points to a different commit" >&2
  exit 1
fi

printf '%s\n' "$notes" | gh release create "$tag" --repo "$repo" \
  --verify-tag --latest --title "$tag" --notes-file -

# Warm the Go module proxy after publishing; failures do not fail the release.
for url in \
  "https://proxy.golang.org/github.com/$repo/@v/$tag.zip" \
  "https://sum.golang.org/lookup/github.com/$repo@$tag" \
  "https://pkg.go.dev/github.com/$repo@$tag"; do
  curl -sf --max-time 10 "$url" -o /dev/null || echo "Could not warm $url" >&2
done
