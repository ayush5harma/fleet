#!/usr/bin/env python3
"""ios-setup: bring an iPhone or iPad to the state a manifest declares.

Runs from the checkout (scripts/ios-setup.py) and from the copy fleet deploys
to ~/.local/bin, which has the same lib/ beside it. docs/ios-setup.md has the
whole story.
"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "lib"))

from iossetup.cli import main  # noqa: E402

if __name__ == "__main__":
    sys.exit(main())
