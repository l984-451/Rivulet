#!/bin/sh
# Xcode Cloud sets the build number itself, so a tag build must match it or fail.
set -e

[ -n "${CI_TAG:-}" ] || { echo "Not a tag build, build number is ${CI_BUILD_NUMBER:-unknown}."; exit 0; }

WANTED="${CI_TAG##*-}"
case "$WANTED" in
    ''|*[!0-9]*)
        echo "Cannot read a build number from tag '$CI_TAG' (expected vX.Y.Z-<build>)."
        exit 1
        ;;
esac

if [ "$WANTED" != "${CI_BUILD_NUMBER:-}" ]; then
    echo "Tag $CI_TAG wants build $WANTED but Xcode Cloud will use ${CI_BUILD_NUMBER:-unset}."
    echo "In App Store Connect: Xcode Cloud > Settings > Build Number > Next Build Number, set it to $WANTED, then rebuild the tag."
    exit 1
fi
echo "Build number $WANTED matches tag $CI_TAG."
