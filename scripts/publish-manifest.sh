#!/usr/bin/env bash
set -Eeuo pipefail

image_name="${DSH_PUBLISH_IMAGE:?DSH_PUBLISH_IMAGE is required}"
image_tags="${DSH_PUBLISH_TAGS:?DSH_PUBLISH_TAGS is required}"
amd64_digest="${DSH_AMD64_DIGEST:?DSH_AMD64_DIGEST is required}"
arm64_digest="${DSH_ARM64_DIGEST:?DSH_ARM64_DIGEST is required}"

for digest in "$amd64_digest" "$arm64_digest"; do
    if [[ ! "$digest" =~ ^sha256:[a-f0-9]{64}$ ]]; then
        printf 'Invalid image digest: %s\n' "$digest" >&2
        exit 1
    fi
done
if [[ "$amd64_digest" == "$arm64_digest" ]]; then
    printf 'The amd64 and arm64 build digests must be different.\n' >&2
    exit 1
fi

arguments=()
while IFS= read -r tag; do
    [[ -n "$tag" ]] || continue
    if [[ "$tag" != "$image_name":* ]]; then
        printf 'Image tag does not belong to %s: %s\n' "$image_name" "$tag" >&2
        exit 1
    fi
    arguments+=(--tag "$tag")
done <<< "$image_tags"
if [[ ${#arguments[@]} == 0 ]]; then
    printf 'At least one publication tag is required.\n' >&2
    exit 1
fi

# Only assemble existing registry manifests; never rebuild their contents.
docker buildx imagetools create "${arguments[@]}" \
    "$image_name@$amd64_digest" "$image_name@$arm64_digest"
