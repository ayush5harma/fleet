#!/bin/sh
# fleet-launchd-job: a launchd job's program, copied under the job's name so
# macOS lists it by that name. It waits for the Nix store, then is the job.
/bin/wait4path /nix/store && exec "$@"
