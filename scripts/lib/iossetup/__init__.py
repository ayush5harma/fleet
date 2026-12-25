"""ios-setup: bring an iPhone or iPad to a declared state from a Mac.

Standard library only. Everything that touches a device is an external tool
found on PATH (pymobiledevice3, ideviceinstaller, go-ios, ipatool, Apple's own
codesign and security), so this runs from a plain checkout as well as from the
copy fleet deploys.
"""

__version__ = "1"
