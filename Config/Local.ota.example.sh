# shellcheck shell=bash
# SPDX-License-Identifier: AGPL-3.0-only
# shellcheck disable=SC2034
# Copy to Config/Local.ota.sh (gitignored). Only `make ota` reads it.

# HTTPS address of the OTA page. Builds appear under $OTA_BASE_URL/nordveil/.
OTA_BASE_URL="https://ota.example.com"

# The server needs an ssh-mldsa44-ed25519 host key.
OTA_SSH_HOST="user@ota.example.com"
OTA_SSH_KEY="$HOME/.ssh/id_ota"

# Runs on the server with the app slug as its argument, and reads a tar from standard input
# that holds the IPA, manifest.plist, and meta.json.
OTA_RECEIVER_CMD="ota-receive"
