#!/bin/sh
# exec retains this PID; rc-spawned child shells must not activate the parent.
MACIDEA_VENV_ROOT_PID=$$
export MACIDEA_VENV_ROOT_PID
exec "$@"
