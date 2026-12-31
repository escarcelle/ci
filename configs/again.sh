# shellcheck shell=bash
# again <command> [<argument>...]: runs what asks something outside, up to three times. GitHub's
# registry, for one, refuses a push now and then ("denied") that it takes a little later, and says
# "not found" for an image that is there.
again() { "$@" || { sleep 10 && "$@"; } || { sleep 30 && "$@"; }; }
