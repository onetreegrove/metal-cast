#!/bin/bash
# Input is mandatory for packaging. Keep prerelease labels out of the numeric short version.
metalcast_version() {
    local value="${1#v}"
    local pattern='^[1-9][0-9]{0,3}\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)(-rc\.([1-9][0-9]{0,2}))?$'
    if ! [[ "$value" =~ $pattern ]]; then
        echo "Expected x.y.z or x.y.z-rc.N" >&2
        return 1
    fi
    local number="${BASH_REMATCH[4]:-}"
    if [[ -n "$number" ]] && (( number > 255 )); then
        echo "RC number must be 1...255" >&2
        return 1
    fi
    if [[ "$value" != "$(cat VERSION)" ]]; then
        echo "Version does not match VERSION" >&2
        return 1
    fi
    VERSION="$value"
    SHORT_VERSION="${VERSION%%-*}"
    BUNDLE_VERSION="$SHORT_VERSION${number:+fc$number}"
}
