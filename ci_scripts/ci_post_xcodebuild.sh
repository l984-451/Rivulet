#!/bin/sh
# Xcode Cloud post-xcodebuild: after a good archive, upload dSYMs and attach the IPA to the tag's release.
cd "${CI_PRIMARY_REPOSITORY_PATH:?CI_PRIMARY_REPOSITORY_PATH is not set}" || exit 1

# Runs even when xcodebuild failed; only an archive that succeeded matters.
[ -n "${CI_ARCHIVE_PATH:-}" ] && [ "${CI_XCODEBUILD_EXIT_CODE:-1}" = "0" ] || { echo "No successful archive, nothing to do."; exit 0; }

upload_dsyms() {
    if [ -z "${SENTRY_AUTH_TOKEN:-}" ]; then
        echo "No SENTRY_AUTH_TOKEN set, skipping dSYM upload."
        return 0
    fi
    # Sentry's release binary: Homebrew on Xcode Cloud refuses the tap's renamed formula.
    CLI=$(command -v sentry-cli) || {
        CLI="$(mktemp -d)/sentry-cli"
        curl -sSfL -o "$CLI" https://github.com/getsentry/sentry-cli/releases/latest/download/sentry-cli-Darwin-universal \
            && chmod +x "$CLI" || return 1
    }
    "$CLI" --url "${SENTRY_URL:-https://errors.gurleystudios.com}" debug-files upload \
        --auth-token "$SENTRY_AUTH_TOKEN" \
        --org "${SENTRY_ORG:-}" \
        --project "${SENTRY_PROJECT:-}" \
        --include-sources \
        "$CI_ARCHIVE_PATH"
}

# GitHub slug from GITHUB_REPOSITORY, else from the clone's origin URL.
repo_slug() {
    [ -n "${GITHUB_REPOSITORY:-}" ] && { echo "$GITHUB_REPOSITORY"; return; }
    git remote get-url origin | sed -e 's#\.git$##' -e 's#.*[:/]\([^/:]*/[^/:]*\)$#\1#'
}

api() {
    curl -sS -H "Authorization: Bearer $GITHUB_TOKEN" -H "Accept: application/vnd.github+json" \
        -H "X-GitHub-Api-Version: 2022-11-28" "$@"
}

# The run's tag; a run started on a branch takes the tag on its commit that names its build number.
release_tag() {
    [ -n "${CI_TAG:-}" ] && { echo "$CI_TAG"; return; }
    git ls-remote --tags origin 2>/dev/null | sed 's/\^{}$//' | awk -v c="${CI_COMMIT:-}" -v n="${CI_BUILD_NUMBER:-}" \
        'n != "" && $1 == c && $2 ~ ("-" n "$") { sub("refs/tags/", "", $2); print $2; exit }'
}

publish_release() {
    TAG=$(release_tag)
    [ -n "$TAG" ] || { echo "No tag for build ${CI_BUILD_NUMBER:-unknown} on this commit, skipping GitHub release."; return 0; }
    [ -n "${GITHUB_TOKEN:-}" ] || { echo "GITHUB_TOKEN not set, skipping GitHub release."; return 0; }
    case "${CI_PRODUCT_PLATFORM:-}" in
        tvOS) ASSET="Rivulet.ipa" ;;
        iOS) ASSET="Rivulet-iOS.ipa" ;;
        *) echo "No release asset for platform '${CI_PRODUCT_PLATFORM:-}'."; return 0 ;;
    esac

    # Prefer a ready .ipa; otherwise zip the exported .app into Payload/.
    SRC="${CI_APP_STORE_SIGNED_APP_PATH:-}"
    [ -e "$SRC" ] || { echo "No App Store signed output at '$SRC'."; return 1; }
    WORK=$(mktemp -d)
    IPA=$(find "$SRC" -maxdepth 2 -name '*.ipa' | head -n 1)
    if [ -n "$IPA" ]; then
        cp "$IPA" "$WORK/$ASSET"
    else
        APP="$SRC"
        case "$SRC" in *.app) ;; *) APP=$(find "$SRC" -maxdepth 2 -name '*.app' | head -n 1) ;; esac
        [ -d "$APP" ] || { echo "No .ipa or .app under $SRC."; return 1; }
        mkdir "$WORK/Payload" && cp -R "$APP" "$WORK/Payload/" || return 1
        (cd "$WORK" && zip -qry "$ASSET" Payload) || return 1
    fi

    SLUG=$(repo_slug)
    API="https://api.github.com/repos/$SLUG"
    REL="$WORK/release.json"
    CODE=$(api -o "$REL" -w '%{http_code}' "$API/releases/tags/$TAG")
    if [ "$CODE" = "404" ]; then
        # Another platform may create it first; a 422 here just means re-read it.
        api -o "$REL" -X POST "$API/releases" \
            -d "{\"tag_name\":\"$TAG\",\"name\":\"Rivulet $TAG\",\"generate_release_notes\":true,\"make_latest\":\"true\"}" >/dev/null
        CODE=$(api -o "$REL" -w '%{http_code}' "$API/releases/tags/$TAG")
    fi
    [ "$CODE" = "200" ] || { echo "Could not get release for $TAG (HTTP $CODE)."; return 1; }
    ID=$(plutil -extract id raw -o - "$REL") || return 1

    # Replace an asset of the same name.
    i=0
    while NAME=$(plutil -extract "assets.$i.name" raw -o - "$REL" 2>/dev/null); do
        if [ "$NAME" = "$ASSET" ]; then
            api -X DELETE "$API/releases/assets/$(plutil -extract "assets.$i.id" raw -o - "$REL")" >/dev/null
        fi
        i=$((i + 1))
    done

    CODE=$(api -o /dev/null -w '%{http_code}' -X POST -H "Content-Type: application/octet-stream" \
        --data-binary "@$WORK/$ASSET" "https://uploads.github.com/repos/$SLUG/releases/$ID/assets?name=$ASSET")
    [ "$CODE" = "201" ] || { echo "Upload of $ASSET failed (HTTP $CODE)."; return 1; }
    echo "Attached $ASSET to release $TAG."
}

# Neither step may fail a build that already archived.
upload_dsyms || echo "WARNING: dSYM upload failed."
publish_release || echo "WARNING: GitHub release publish failed."
exit 0
