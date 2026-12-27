#!/bin/bash
# Builds transmission-daemon for macOS from the source of the newest Transmission,
# and publishes it as a release on GitHub. Asks before it publishes.
#
#   ./release.sh               builds and publishes the newest version, or finishes
#                              a release that was not completely published
#   ./release.sh --rebuild     builds the version in version.txt again, with the
#                              next build number
#   ./release.sh --build-only  publishes nothing. Also works with --rebuild.
#
# Everything goes to the folder "build". See README.md.
set -euo pipefail
cd "$(dirname "$0")"

upstream="transmission/transmission"
repository="stgm/transmission-macos"
processors="x86_64 arm64"
minimum_macos="15.0"
identifier="nl.stgm.transmission-daemon"

# The licence of each library in the "third-party" folder of the source. The
# script stops when upstream adds or removes one, so that this list stays right.
# "-" is for what is not in the program, or has no licence text (wildmat).
libraries="
dht                    LICENCE
fast_float             LICENSE-MIT
fmt                    LICENSE
googletest             -
libb64                 LICENSE.md
libdeflate             COPYING
libevent               LICENSE
libnatpmp              LICENSE
libpsl                 LICENSE src/LICENSE.chromium list/LICENSE
libutp                 LICENSE
madler-crcany          LICENSE
miniupnp               LICENSE
rapidjson              license.txt
rpavlik-cmake-modules  -
small                  LICENSE
utfcpp                 LICENSE
wide-integer           LICENSE_1_0.txt
wildmat                -
"

step="Start"
daemon_pid=""
finish() {
    local status=$?
    if [ -n "$daemon_pid" ]; then kill "$daemon_pid" 2>/dev/null || true; fi
    if [ "$status" -ne 0 ]; then echo "Stopped at: $step" >&2; fi
}
trap finish EXIT

begin() { step="$1"; echo "== $1"; }
fail() { echo "$1" >&2; exit 1; }
sha256() { shasum -a 256 "$1" | cut -d " " -f 1; }
recorded() { if [ -f version.txt ]; then sed -n "s/^$1=//p" version.txt; fi; }
# The first build has the number of upstream. The next ones add a fourth number.
release_name() { if [ "$2" -gt 0 ]; then echo "$1.$2"; else echo "$1"; fi; }

# Whether a release is public. GitHub does not find drafts by their tag.
is_published() {
    local answer
    if answer=$(gh api "repos/$repository/releases/tags/v$1" --jq .tag_name 2>&1); then return 0; fi
    [[ "$answer" == *"HTTP 404"* ]] || fail "GitHub did not answer: $answer"
    return 1
}

require_no_changes() {
    [ -z "$(git status --porcelain)" ] || fail "There are changes that are not committed."
}

build_only=no
rebuild=no
for option in "$@"; do
    case "$option" in
        --build-only) build_only=yes ;;
        --rebuild) rebuild=yes ;;
        *) fail "Use: ./release.sh [--rebuild] [--build-only]" ;;
    esac
done

begin "Check the tools"
for tool in cmake gh git xcrun codesign python3; do
    command -v "$tool" >/dev/null || fail "$tool is missing. See README.md."
done
certificate=$(security find-identity -v -p codesigning |
    sed -n 's/^ *[0-9]*) \([0-9A-F]*\) "Developer ID Application: .*/\1/p' | head -n 1)
[ -n "$certificate" ] || fail "There is no Developer ID Application certificate on this Mac."

old=$(recorded version)
old_build=$(recorded build)
# Whether to finish a release that is in version.txt, but not public.
unfinished=no
if [ "$build_only" = no ]; then
    begin "Check the repository"
    [[ "$(git config --get remote.origin.url)" =~ github\.com[:/]"$repository"(\.git)?$ ]] ||
        fail "The remote \"origin\" is not $repository on GitHub."
    [ "$(git branch --show-current)" = main ] || fail "This is not the branch main."
    require_no_changes
    git fetch --quiet --tags origin main
    commit=$(git rev-parse HEAD)
    pushed=$(git rev-parse origin/main)
    if [ -n "$old" ] && [ "$rebuild" = no ] && ! is_published "$(release_name "$old" "$old_build")"; then
        unfinished=yes
    fi
    # When pushing failed, the commit of an unfinished release is only here.
    if [ "$commit" != "$pushed" ]; then
        [ "$unfinished" = yes ] && [ "$(git rev-parse HEAD~1)" = "$pushed" ] &&
            [ "$(git diff --name-only HEAD~1 HEAD)" = version.txt ] ||
            fail "The branch main is not the same as on GitHub."
    fi
fi

begin "Find the version"
if [ "$rebuild" = yes ]; then
    [ -n "$old" ] || fail "There is no version in version.txt to build again."
    version="$old"
    build=$((old_build + 1))
elif [ "$unfinished" = yes ]; then
    version="$old"
    build="$old_build"
else
    version=$(gh api "repos/$upstream/releases/latest" --jq .tag_name)
    build=0
    if [ "$version" = "$old" ]; then build="$old_build"; fi
fi
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "\"$version\" is not a version such as 4.1.5."
if [ -n "$old" ] && [ "$(printf '%s\n' "$old" "$version" | sort -V | tail -n 1)" != "$version" ]; then
    fail "The newest release ($version) is older than the one in version.txt ($old)."
fi
address="repos/$upstream/releases/tags/$version"
release=$(release_name "$version" "$build")
tag="v$release"
echo "Transmission $version, release $release"

if [ "$build_only" = no ]; then
    if is_published "$release"; then
        echo "Release $release is already published. Use --rebuild to make another build of it."
        exit 0
    fi
    if git rev-parse --quiet --verify "refs/tags/$tag" >/dev/null; then
        [ "$unfinished" = yes ] || fail "The tag $tag already exists."
        [ "$(git rev-parse "$tag^{commit}")" = "$commit" ] ||
            fail "There are commits after $tag, which was not published. Use --rebuild to make the next number."
    fi
    if [ "$unfinished" = yes ]; then echo "This finishes a release that was not completely published."; fi
fi

source_file="transmission-$version.tar.xz"
expected=$(gh api "$address" --jq ".assets[] | select(.name == \"$source_file\") | .digest")
expected="${expected#sha256:}"
[[ "$expected" =~ ^[0-9a-f]{64}$ ]] || fail "GitHub gives no checksum for $source_file."
if [ "$version" = "$old" ] && [ "$expected" != "$(recorded sha256)" ]; then
    fail "The checksum of $source_file is not the one in version.txt. Upstream has changed the file."
fi

begin "Download the source"
mkdir -p build/downloads
download="build/downloads/$source_file"
if [ ! -f "$download" ] || [ "$(sha256 "$download")" != "$expected" ]; then
    curl -q --fail --location --proto "=https" --progress-bar --output "$download" \
        "https://github.com/$upstream/releases/download/$version/$source_file"
fi
[ "$(sha256 "$download")" = "$expected" ] || fail "The checksum of $source_file is not correct."

work="$PWD/build/$release"
rm -rf "$work"
mkdir -p "$work/release" "$work/logs"
tar -x -f "$download" -C "$work"
source="$work/transmission-$version"

begin "Check the list of libraries"
found=$(cd "$source/third-party" && find . -mindepth 1 -maxdepth 1 -type d | sed 's|^\./||' | sort)
known=$(echo "$libraries" | awk 'NF { print $1 }' | sort)
[ "$found" = "$known" ] || {
    diff <(echo "$known") <(echo "$found") >&2 || true
    fail "Upstream has other libraries than this script knows. Change the list in release.sh."
}

# Builds the daemon for one processor. Each build has its own copy of the source,
# because CMake writes a file in it.
build_program() {
    local processor="$1"
    local folder="$work/$processor" log="$work/logs/$processor.log"
    local source="$folder/source"

    mkdir -p "$folder"
    cp -R "$work/transmission-$version" "$source"
    cmake -S "$source" -B "$folder/build" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES="$processor" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET="$minimum_macos" \
        "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local" \
        -DENABLE_DAEMON=ON -DENABLE_CLI=OFF -DENABLE_GTK=OFF -DENABLE_MAC=OFF -DENABLE_QT=OFF \
        -DENABLE_UTILS=OFF -DENABLE_TESTS=OFF -DENABLE_NLS=OFF \
        -DINSTALL_DOC=OFF -DINSTALL_WEB=ON -DREBUILD_WEB=OFF \
        -DRUN_CLANG_TIDY=OFF -DWITH_SYSTEMD=OFF -DWITH_CRYPTO=ccrypto \
        -DUSE_SYSTEM_EVENT2=OFF -DUSE_SYSTEM_DEFLATE=OFF -DUSE_SYSTEM_DHT=OFF \
        -DUSE_SYSTEM_MINIUPNPC=OFF -DUSE_SYSTEM_NATPMP=OFF -DUSE_SYSTEM_UTP=OFF \
        -DUSE_SYSTEM_B64=OFF -DUSE_SYSTEM_PSL=OFF >"$log" 2>&1
    cmake --build "$folder/build" --parallel "$jobs" >>"$log" 2>&1
    cmake --install "$folder/build" --prefix "$folder/installed" --strip >>"$log" 2>&1
}

# Signs and packs the daemon for one processor.
make_archive() {
    local processor="$1"
    local folder="$work/$processor"
    local content="$folder/content"

    begin "Sign and pack for $processor"
    mkdir -p "$content/licenses/third-party"
    cp "$folder/installed/bin/transmission-daemon" "$content/"
    cp -R "$folder/installed/share/transmission/public_html" "$content/web"
    cp "$source/COPYING" "$source/AUTHORS" "$source"/licenses/*.txt "$content/licenses/"
    echo "$libraries" | while read -r library files; do
        if [ -z "$library" ] || [ "$files" = "-" ]; then continue; fi
        for file in $files; do
            cp "$source/third-party/$library/$file" \
                "$content/licenses/third-party/$library-$(echo "$file" | tr / -)"
        done
    done
    echo "$release" >"$content/release.txt"
    codesign --force --options runtime --timestamp --identifier "$identifier" \
        --sign "$certificate" "$content/transmission-daemon"
    COPYFILE_DISABLE=1 tar -c -z -f "$work/release/$(archive_name "$processor")" \
        --no-xattrs --uid 0 --gid 0 --uname root --gname wheel \
        -C "$content" transmission-daemon web licenses release.txt
}

archive_name() { echo "transmission-daemon_${release}_macos_$1.tar.gz"; }

# Unpacks an archive again, and checks the program in it.
check_archive() {
    local processor="$1"
    local folder="$work/$processor/check"
    local program="$folder/transmission-daemon"

    begin "Check the archive for $processor"
    mkdir -p "$folder"
    tar -x -z -f "$work/release/$(archive_name "$processor")" -C "$folder"

    [ "$(lipo -archs "$program")" = "$processor" ] || fail "The program is for another processor."

    local others
    others=$(otool -L "$program" | tail -n +2 | awk '{ print $1 }' | grep -v -E '^(/usr/lib|/System/Library)/' || true)
    [ -z "$others" ] || fail "The program needs libraries that do not come with macOS: $others"

    local minimum
    minimum=$(vtool -show-build "$program" | awk '$1 == "minos" { print $2 }')
    [ "$minimum" = "$minimum_macos" ] || fail "The program needs macOS $minimum, not $minimum_macos."

    codesign --verify --strict -R "=identifier \"$identifier\" and anchor apple generic and certificate leaf[subject.OU] = \"$team\"" \
        "$program" || fail "The signature is not correct."

    # The daemon writes its version to the error output.
    local text
    text=$("$program" --version 2>&1)
    [[ "$text" == "transmission-daemon $version ("* ]] || fail "The program has another version: $text"
    echo "$text"

    check_web_page "$folder"
}

# Starts the daemon for this Mac only, and asks for its web page.
check_web_page() {
    local folder="$1" port=$((20000 + RANDOM % 20000))
    local page="http://127.0.0.1:$port/transmission/web/"
    if nc -z 127.0.0.1 "$port" 2>/dev/null; then fail "Port $port is in use. Run the script again."; fi

    mkdir -p "$folder/home" "$folder/downloads"
    HOME="$folder/home" TRANSMISSION_WEB_HOME="$folder/web" "$folder/transmission-daemon" --foreground \
        --config-dir "$folder/home/config" --download-dir "$folder/downloads" \
        --port "$port" --rpc-bind-address 127.0.0.1 --no-auth \
        --peerport "$((port + 1))" --bind-address-ipv4 127.0.0.1 --bind-address-ipv6 ::1 \
        --no-dht --no-lpd --no-portmap >"$folder/daemon.log" 2>&1 &
    daemon_pid=$!
    # The first attempts can fail, while the daemon is starting.
    curl -q --silent --fail --noproxy "*" --retry 20 --retry-delay 1 --retry-connrefused \
        --output "$folder/page.html" "$page" || fail "The web page does not load. See $folder/daemon.log."
    kill "$daemon_pid"
    wait "$daemon_pid" || fail "The daemon did not stop normally. See $folder/daemon.log."
    daemon_pid=""
    cmp -s "$folder/page.html" "$folder/web/index.html" || fail "The daemon gives another web page than the one in the archive."
    echo "The web page loads"
}

team=$(security find-certificate -a -c "Developer ID Application" -Z -p | awk -v hash="$certificate" '
    /^SHA-1 hash: / { wanted = ($3 == hash) }
    wanted && /BEGIN CERTIFICATE/ { copy = 1 }
    copy { print }
    /END CERTIFICATE/ { copy = 0 }' |
    openssl x509 -noout -subject -nameopt multiline | awk '$1 == "organizationalUnitName" { print $3 }')
[ -n "$team" ] || fail "Could not read the team of the certificate."

begin "Build for $processors (logs: $work/logs)"
# The builds run at the same time and share the processor cores.
jobs=$(($(sysctl -n hw.ncpu) / $(echo "$processors" | wc -w)))
if [ "$jobs" -lt 1 ]; then jobs=1; fi
builds=""
for processor in $processors; do
    build_program "$processor" &
    builds="$builds $processor:$!"
done
failed=""
for item in $builds; do
    wait "${item#*:}" || failed="$failed ${item%%:*}"
done
[ -z "$failed" ] || fail "The build failed for:$failed. See the logs."

for processor in $processors; do
    make_archive "$processor"
    check_archive "$processor"
done

begin "Make the list of checksums"
cp "$download" "$work/release/"
(cd "$work/release" && shasum -a 256 -- *.tar.gz *.tar.xz >checksums.txt)

echo
echo "Release $release of Transmission $version"
echo "Release notes: https://github.com/$upstream/releases/tag/$version"
echo "Files in $work/release:"
ls -lh "$work/release" | awk 'NR > 1 { print "  " $5 "  " $9 }'
cat "$work/release/checksums.txt"
if [ "$build_only" = yes ]; then exit 0; fi

begin "Ask"
printf 'Publish %s to %s? Type "yes" to publish: ' "$tag" "$repository"
read -r answer || true
if [ "$answer" != yes ]; then
    echo "Nothing was published."
    exit 0
fi

begin "Commit and push"
# Building took a while, so check again.
require_no_changes
[ "$(git rev-parse HEAD)" = "$commit" ] || fail "There is a new commit. Run the script again."
if [ "$unfinished" = no ]; then
    printf 'version=%s\nbuild=%s\nsha256=%s\n' "$version" "$build" "$expected" >version.txt
    git add version.txt
    git commit --quiet --message "Transmission $release" || {
        # Puts back the old file, or none.
        git reset --quiet -- version.txt
        git checkout --quiet -- version.txt 2>/dev/null || rm -f version.txt
        fail "Could not commit version.txt."
    }
fi
if ! git rev-parse --quiet --verify "refs/tags/$tag" >/dev/null; then
    git tag --annotate "$tag" --message "Transmission $release"
fi
# Both or neither.
git push --quiet --atomic origin main "refs/tags/$tag"

begin "Upload"
draft_ids() {
    gh api --paginate "repos/$repository/releases" --jq ".[] | select(.draft and .tag_name == \"$tag\") | .id"
}
for id in $(draft_ids); do
    echo "Deleting an unfinished draft"
    gh api --method DELETE "repos/$repository/releases/$id"
done
cat >"$work/notes.md" <<NOTES
\`transmission-daemon\` $version for macOS $minimum_macos or newer. This is not an official build.
See the [release notes of Transmission $version](https://github.com/$upstream/releases/tag/$version).

- \`$(archive_name x86_64)\` is for Intel
- \`$(archive_name arm64)\` is for Apple silicon

The programs may be used under the GNU GPL version 2 or version 3. They were built from
\`$source_file\`, which is here too and has not been changed. It includes the source of the
libraries and the web page. The build options are in
[release.sh](https://github.com/$repository/blob/$tag/release.sh).
NOTES
gh release create "$tag" --repo "$repository" --verify-tag --draft --title "Transmission $release" \
    --notes-file "$work/notes.md" "$work/release"/*
id=$(draft_ids)
[[ "$id" =~ ^[0-9]+$ ]] || fail "GitHub does not have one draft of $tag. Run the script again."

begin "Compare the checksums on GitHub"
uploaded=$(gh api "repos/$repository/releases/$id" --jq '.assets[] | (.digest | ltrimstr("sha256:")) + "  " + .name' | sort)
local_files=$(cd "$work/release" && shasum -a 256 -- * | sort)
[ "$uploaded" = "$local_files" ] || fail "The files on GitHub are not the same. The release is still a draft."

begin "Publish"
gh api --method PATCH "repos/$repository/releases/$id" -F draft=false -f make_latest=true --jq .html_url
# This address always leads to the newest release.
for attempt in 1 2 3 4 5; do
    newest=$(curl -q --silent --fail --proto "=https" --head --output /dev/null --write-out "%{redirect_url}" \
        "https://github.com/$repository/releases/latest" || true)
    if [ "$newest" = "https://github.com/$repository/releases/tag/$tag" ]; then
        echo "Published $tag"
        exit 0
    fi
    sleep "$attempt"
done
fail "The release is public, but GitHub does not show it as the latest one yet. Look at https://github.com/$repository/releases"
