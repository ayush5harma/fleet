#!/bin/bash -p
# `fleet-approver`: `remote-access approver` from root's own copy in the system
# profile (sc.features.phoneApproval, docs/phone-approval.md). The owner runs
# it with sudo, so nothing of theirs comes along: -p reads no BASH_ENV and
# imports no functions, env -i drops every variable, and the script beside
# this file is in the store. LANG is for pbpaste, which turns a device name in
# the key's comment into MacRoman without one.
self="$(/usr/bin/readlink -f "${BASH_SOURCE[0]}")" || exit 1
exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/root LANG=en_US.UTF-8 \
  /bin/bash -p "${self%/*}/remote-access.sh" approver "$@"
