#!/bin/sh
set -eu
CDPATH= cd -P "$(dirname "$0")/.."

case "$#:$*" in
    0:|1:--publish) ;;
    *)
        printf '%s\n' 'Usage: sh scripts/readme-screenshot.sh [--publish]' >&2
        exit 2
        ;;
esac

asset=spaceds-preview.png
image="dist/$asset"
sh scripts/build.sh
dist/SpaceDS.app/Contents/MacOS/SpaceDS --readme-screenshot "$PWD/$image"
printf 'Preview: %s/%s\n' "$PWD" "$image"
[ "$#" -ne 0 ] || exit 0

repo=Bari-Khairullin/spaceds
tag=readme-preview
legacy=docs/screenshot.jpg
url="https://github.com/$repo/releases/download/$tag/$asset"
if [ -e "$legacy" ] && ! git diff HEAD --quiet -- "$legacy"; then
    printf 'Resolve local changes to %s before publishing.\n' "$legacy" >&2
    exit 1
fi

readme_image='src="(docs/screenshot\.jpg|https://github\.com/Bari-Khairullin/spaceds/releases/download/readme-preview/spaceds-preview\.png)(\?v=[^"]+)?"'
if [ "$(grep -Ec "$readme_image" README.md)" -ne 1 ]; then
    printf '%s\n' 'Expected a single SpaceDS preview link in README.md.' >&2
    exit 1
fi

releases=$(gh api --paginate "repos/$repo/releases" --jq '.[].tag_name')
if printf '%s\n' "$releases" | grep -Fxq "$tag"; then
    gh release upload --repo "$repo" "$tag" "$image" --clobber
else
    gh release create --repo "$repo" "$tag" "$image" --prerelease --latest=false \
        --title 'README preview' --notes 'Current SpaceDS preview for README.md.'
fi

version=$(shasum -a 256 "$image" | cut -c1-16)
download=$(mktemp dist/.readme-download.XXXXXX)
trap 'rm -f "$download"' EXIT
curl -fsSL --retry 3 --retry-all-errors -o "$download" "$url?v=$version"
cmp "$image" "$download"
SPACEDS_PREVIEW_PATTERN=$readme_image SPACEDS_PREVIEW_SRC="$url?v=$version" \
    perl -pi -e 's/$ENV{SPACEDS_PREVIEW_PATTERN}/src="$ENV{SPACEDS_PREVIEW_SRC}"/' README.md
if [ -f "$legacy" ] && git ls-files --error-unmatch "$legacy" >/dev/null 2>&1; then
    rm "$legacy"
fi
printf '%s\n' 'Published the preview and updated README.md.'
