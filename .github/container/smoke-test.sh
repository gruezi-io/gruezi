#!/usr/bin/env bash
set -euo pipefail
image=${1:?Expected an image reference}
version=${2:?Expected a release version}
arch=${3:?Expected an image architecture}
options=(--platform "linux/$arch" --rm --read-only --network=none --cap-drop=ALL --security-opt=no-new-privileges)

actual="$(docker run "${options[@]}" "$image" --version)"
read -r name reported_version _ <<<"$actual"
[[ "$name" == gruezi && "$reported_version" == "$version" ]] ||
    { echo "Unexpected image version: $actual" >&2; exit 1; }
docker run "${options[@]}" --entrypoint /bin/sh "$image" -ec '
    for tool in ip arping ndisc6; do command -v "$tool"; done
'
