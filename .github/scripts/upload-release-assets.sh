#!/usr/bin/env bash
# 上传构建产物到 GitHub Release。
# GitHub 单个 release asset 上限 2147483647 bytes，超过时上传会以
# HTTP 422 "size must be less than 2147483648" 失败。这里对超限的 ISO
# 先做本地切分：把 ISO 拆成 <file>.part.NN，并附 <file>.reassembly.txt，
# 再逐个上传，用户侧用 `cat <file>.part.* > <file>` 还原。
#
# 用法: upload-release-assets.sh <tag> <repo> <artifact-dir> [notes-file]
#   notes-file 可选，用于 release 还不存在时的 create。
#
# 可覆盖环境变量（本地自测用）:
#   MINIOS_ASSET_LIMIT_BYTES  默认 2147483648
#   MINIOS_MAX_PART_BYTES     默认 1999m（split -b 支持 k/m/g 后缀）
set -euo pipefail

tag=${1:?usage: $0 <tag> <repo> <artifact-dir> [notes-file]}
repo=${2:?usage: $0 <tag> <repo> <artifact-dir> [notes-file]}
dir=${3:?usage: $0 <tag> <repo> <artifact-dir> [notes-file]}
notes=${4:-}

limit=${MINIOS_ASSET_LIMIT_BYTES:-2147483648}
max_part=${MINIOS_MAX_PART_BYTES:-1999m}

upload() {
    echo "  upload: $(basename "$1")"
    gh release upload "$tag" "$1" --repo "$repo" --clobber
}

# release 由 release.yml 建好并带 notes；这里只兜底缺失的情况
if ! gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
    echo "release $tag 尚不存在，创建之"
    if [ -n "$notes" ] && [ -f "$notes" ]; then
        gh release create "$tag" --repo "$repo" --title "$tag" --notes-file "$notes"
    else
        gh release create "$tag" --repo "$repo" --title "$tag" --generate-notes
    fi
fi

while IFS= read -r -d '' f; do
    size=$(stat -c%s "$f")
    if [ "$size" -ge "$limit" ] && [[ "${f,,}" == *.iso ]]; then
        echo "  split: $(basename "$f") (${size} bytes) into parts of ${max_part}"
        rm -f "$f".part.*
        split -d -a 2 -b "$max_part" "$f" "$f".part.
        {
            printf '%s\n' \
                "This asset is split because a single GitHub release asset may not exceed 2 GiB." \
                "" \
                "Reassemble:" \
                "  cat $(basename "$f").part.* > $(basename "$f")" \
                "  sha256sum -c $(basename "$f").sha256   # if the .sha256 asset is present" \
                "" \
                "Parts in order:"
            for p in "$f".part.*; do printf '  %s  %s bytes\n' "$(basename "$p")" "$(stat -c%s "$p")"; done
        } >"$f.reassembly.txt"
        upload "$f.reassembly.txt"
        rm -f "$f.reassembly.txt"
        for p in "$f".part.*; do
            upload "$p"
        done
    else
        upload "$f"
    fi
done < <(find "$dir" -type f -print0)

echo "上传完成"
