"""genesis-pi: the contract consumer of the pi agent sandbox image.

The package validates the launcher's provisioning contract, places the
non-secret configuration pi needs, and reports what it checked. It never
writes a credential, never writes into the workspace's ``.pi/`` directory
and never rewrites an address.
"""

__version__ = "0.1.0"

__all__ = ["__version__"]
