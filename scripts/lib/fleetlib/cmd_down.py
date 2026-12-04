"""fleet down: stop a setup that `fleet up` started."""
from fleetlib import cmd_up

SUMMARY = "stop a running setup by name"


def main(argv):
    return cmd_up.down(argv)
