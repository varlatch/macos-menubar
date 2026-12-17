# shellcheck shell=bash
# Who signs this app, and as what. Sourced by sign-release.sh and
# check-release.sh. Neither value is secret; both must never change: macOS
# ties the login item, notification permission and the user's Keychain
# decisions to them.
# shellcheck disable=SC2034
TEAM_ID=2S65PHTWUR
# shellcheck disable=SC2034
APP_IDENTIFIER=com.varlatch.menubar
