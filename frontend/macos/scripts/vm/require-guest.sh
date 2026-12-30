# Sourced before any test setup. Marker is provisioned only via macvm ssh.
if [[ "$(/usr/sbin/sysctl -n hw.model 2>/dev/null)" != VirtualMac* ||
      "$(/usr/bin/id -un)" != admin ||
      ! -f /private/tmp/clipora-macvm-session ]]; then
    echo 'Refusing to run outside a prepared temporary macvm guest.' >&2
    exit 78
fi
