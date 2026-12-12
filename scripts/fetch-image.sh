#!/usr/bin/env bash
# Gets the sidecar image of one release onto this host and says which way worked. It tries, in this order:
#   1. release files already in dist/ (put there by hand, for a server without internet access)
#   2. the offline image from the mirror on Gitee (the fast one inside China; it comes in parts of under 100 MB)
#   3. the offline image from the release on GitHub
#   4. docker pull from ghcr.io
# A downloaded image is loaded only when it matches the release's .sha256. It writes to dist/ and to docker's
# images, nothing else. Run again, it finds the image and does nothing.
# usage: scripts/fetch-image.sh [tag]              tag is <PHP version>-<build date>. Without one: the tag in
#                                                  .env.example, the release this copy of the repository is from
#        scripts/fetch-image.sh --download [tag]   download and check only, docker not needed: on a machine with
#                                                  internet access, for a server without (copy the files in dist/
#                                                  to dist/ there, then run scripts/fetch-image.sh [tag] there)
# SOURCES="github ghcr" tries only those, in that order (default: "gitee github ghcr").
set -uo pipefail
exec 2>&1      # one stream: a captured run keeps each note under the "trying ..." line it belongs to
cd "$(dirname "$0")/.."
fail() { echo "$*" >&2; echo "RESULT: FAILED"; exit 1; }
REPO_IMAGE=${REPO_IMAGE:-ghcr.io/huangsen365/php85-sidecar}
GITEE_RELEASES=${GITEE_RELEASES:-https://gitee.com/yunbiyun/php85-sidecar-release/releases}
GITHUB_RELEASES=${GITHUB_RELEASES:-https://github.com/huangsen365/php85-sidecar-release/releases}
SOURCES=${SOURCES:-gitee github ghcr}
DIST=${DIST:-$PWD/dist}
CONNECT_TIMEOUT=${CONNECT_TIMEOUT:-15}      # seconds to reach a server before the next way is tried
PULL_TIMEOUT=${PULL_TIMEOUT:-900}           # seconds docker pull may take

only_download=0
[[ ${1:-} == --download ]] && { only_download=1; shift; }
tag=${1:-$(sed -nE 's|^IMAGE=.*/php85-sidecar:(.+)$|\1|p' .env.example 2> /dev/null | head -1)}
tag=${tag#v}
[[ $tag =~ ^[0-9]+\.[0-9]+\.[0-9]+-[0-9]{8}$ ]] \
    || fail "usage: $0 [--download] [tag]      a tag is <PHP version>-<build date>, like 8.5.13-20261122; got '$tag'"
for s in $SOURCES; do
    [[ $s == gitee || $s == github || $s == ghcr ]] || fail "SOURCES names '$s'; the ways are gitee, github and ghcr"
done
image=$REPO_IMAGE:$tag
file=php85-sidecar_$tag.tar.gz
next="next: scripts/deploy.sh $image      (rehearsing on a test host: tests/playground.sh up first)"
# A sidecar is deployed here from another release: then this is an upgrade, and deploy.sh alone would refuse.
has=$(sed -n 's/^IMAGE=//p' "${ENV_FILE:-.env}" 2> /dev/null | head -1)
[[ -z $has || ${has##*:} == "$tag" ]] \
    || next="next: this is an upgrade (.env on this host says IMAGE=$has). Set IMAGE=$image in .env, then scripts/deploy.sh $image      (sites on PHP 8.5 here stop for a few seconds: README 升级镜像)"

if [[ $only_download == 0 ]]; then
    command -v docker > /dev/null || fail "no docker command on this host (to download only: $0 --download $tag)"
    if docker image inspect "$image" > /dev/null 2>&1; then
        echo "the image $image is on this host already"
        echo "$next"
        echo "RESULT: OK"
        exit 0
    fi
fi
for c in curl sha256sum gunzip; do command -v $c > /dev/null || fail "no $c command on this host"; done
mkdir -p "$DIST" || fail "cannot create $DIST"

# The tarball in dist/: the whole file, or its parts in order.
pieces() {
    if [[ -f $DIST/$file ]]; then echo "$DIST/$file"; else ls "$DIST/$file".part-[0-9][0-9] 2> /dev/null; fi
}
# True when dist/ holds the tarball and it matches the .sha256 beside it.
checked() {
    local want p
    want=$(sed -nE '1s/^([0-9a-f]{64})([[:space:]].*)?$/\1/p' "$DIST/$file.sha256" 2> /dev/null)
    mapfile -t p < <(pieces)
    [[ -n $want && ${#p[@]} -gt 0 ]] || return 1
    [[ $(cat "${p[@]}" | sha256sum | cut -d' ' -f1) == "$want" ]]
}
clear_files() { rm -f "$DIST/$file" "$DIST/$file".part-[0-9][0-9] "$DIST/$file.sha256" "$DIST/$file"*.tmp; }

size() { local n; n=$(stat -c %s "$1"); if (( n < 1048576 )); then echo "$n bytes"; else echo "$(( (n + 524288) / 1048576 )) MB"; fi; }
# get <url> <name>: 0 = saved as dist/<name>; 4 = the server has no such file; 1 = anything else, said on stderr.
get() {
    local url=$1 out=$DIST/$2 code rc
    code=$(curl -sS -L --connect-timeout "$CONNECT_TIMEOUT" --speed-limit 1024 --speed-time 60 --retry 1 \
        -o "$out.tmp" -w '%{http_code}' "$url" 2> "$DIST/.fetch-image.err"); rc=$?
    if [[ $rc != 0 ]]; then
        echo "    ${from:+$from: }$2: $(tail -1 "$DIST/.fetch-image.err" | cut -c1-200)" >&2
        rm -f "$out.tmp" "$DIST/.fetch-image.err"
        return 1
    fi
    rm -f "$DIST/.fetch-image.err"
    case $code in
        200) mv -f "$out.tmp" "$out"; echo "    got $2 ($(size "$out"))"; return 0 ;;
        404) rm -f "$out.tmp"; return 4 ;;
        *) rm -f "$out.tmp"; echo "    ${from:+$from: }$2: the server answered $code" >&2; return 1 ;;
    esac
}

# from_release <name> <releases url>: the release's .sha256 and tarball into dist/, checked. A host that limits the
# size of a file carries the tarball as .part-00, .part-01, ... instead: they are taken until one is missing.
from_release() {
    local name=$1 base=$2/download/v$tag n=0 rc part
    from=$name      # get() names it in a failure's line
    echo "trying $name: $base      (a few minutes, without progress lines)"
    clear_files
    get "$base/$file.sha256" "$file.sha256"; rc=$?
    [[ $rc == 4 ]] && echo "    $name has no release v$tag (no $file.sha256 there)" >&2
    [[ $rc == 0 ]] || return 1
    get "$base/$file" "$file"; rc=$?
    if [[ $rc == 4 ]]; then
        while (( n < 50 )); do
            part=$file.part-$(printf %02d $n)
            get "$base/$part" "$part"; rc=$?
            [[ $rc == 0 ]] || break
            n=$((n + 1))
        done
        if [[ $rc != 4 || $n == 0 ]]; then
            [[ $rc == 4 ]] && echo "    $name has the .sha256 of v$tag but not the tarball" >&2
            clear_files
            return 1
        fi
    elif [[ $rc != 0 ]]; then
        clear_files
        return 1
    fi
    if ! checked; then
        echo "    what came from $name does not match $file.sha256: thrown away" >&2
        clear_files
        return 1
    fi
    how=$name
}

how=
if checked; then
    how="the files already in $DIST"
else
    if [[ -e $DIST/$file.sha256 || -n $(pieces) ]]; then
        echo "the files of $tag in $DIST are not complete or do not match their .sha256: getting them again"
    fi
    for s in $SOURCES; do
        case $s in
            gitee) from_release Gitee "$GITEE_RELEASES" && break ;;
            github) from_release GitHub "$GITHUB_RELEASES" && break ;;
            ghcr)
                [[ $only_download == 0 ]] || continue
                echo "trying docker pull $image"
                if out=$(timeout "$PULL_TIMEOUT" docker pull "$image" 2>&1); then how="the registry (docker pull)"; break; fi
                echo "    $(tail -1 <<< "$out" | cut -c1-200)" >&2 ;;
        esac
    done
fi
[[ -n $how ]] || fail "could not get the image of $tag (ways tried: $SOURCES).
By hand: on a machine that reaches one of these pages, download $file.sha256 and $file
(on Gitee the tarball is in parts: $file.part-00, .part-01, ... take them all)
    $GITEE_RELEASES/tag/v$tag
    $GITHUB_RELEASES/tag/v$tag
put the files into $DIST on this host, and run this script again."

if [[ $only_download == 1 ]]; then
    echo "the release files of $tag are in $DIST and match $file.sha256 (from $how)"
    echo "next: copy them into dist/ of this repository on the server, and run scripts/fetch-image.sh $tag there"
    echo "RESULT: OK"
    exit 0
fi
if [[ $how != *pull* ]]; then
    mapfile -t p < <(pieces)
    out=$(cat "${p[@]}" | gunzip | docker load 2>&1) || { tail -3 <<< "$out" >&2; fail "docker load failed"; }
    grep -i '^loaded image' <<< "$out" | sed 's/^/    /'
fi
docker image inspect "$image" > /dev/null 2>&1 || fail "docker has no $image after that (from $how)"
echo "the image $image is on this host, from $how"
if [[ -n $(pieces) ]]; then
    echo "the release files stay in $DIST ($(du -cm $(pieces) | tail -1 | cut -f1) MB): copy them into dist/ on the next server to skip the download there, or delete them"
fi
echo "$next"
echo "RESULT: OK"
