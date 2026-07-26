# Runtime routing drop-ins written by the KumpeDNS API (and CI setup).
#
# - private-suffixes.lua           → dnsdist (dofile)
# - private-forward-zones.list     → pdns-recursor (forward-zones-file)
#
# Admins mark a zone "Private" in the UI; the backend regenerates these files
# so recursive clients using KumpeDNS still get answers from local auth.
# Restart dnsdist + pdns-recursor after changes.
