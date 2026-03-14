# =========================================================
# Speed Guard configuration
# This file is sourced by:
#   flash:/speed_guard_allports.tcl
# =========================================================

# EEM watchdog interval in seconds
set WATCHDOG_TIME 60

# Persistent state file
set STATE_FILE "flash:/speed_guard_state.db"

# Minimum allowed negotiated speed in Mbps
# Ports below this value are treated as bad
set SPEED_THRESHOLD 1000

# Consecutive bad samples before shutdown
set BAD_THRESHOLD 3

# Consecutive good samples before no shutdown
set GOOD_THRESHOLD 2

# If 1, only monitor interfaces matching MONITOR_REGEX
set USE_MONITOR_REGEX 1

# Adjust for your interface naming
# Examples:
#   {^Gi1/0/[0-9]+$}
#   {^(Gi|Te)}
#   {^(Fa|Gi|Te|Twe|Hu|Et|Po)}
set MONITOR_REGEX {^(Fa|Gi|Te|Twe|Hu|Et|Po)[A-Za-z0-9/.\-]+$}

# Safer behavior:
# only "no shutdown" a port if this script previously shut it
set ONLY_REOPEN_IF_SCRIPT_SHUT 1

# If speed cannot be parsed from "show interfaces status", skip that port
set IGNORE_UNPARSEABLE_SPEED 1

# Syslog tag
set LOG_TAG "SPEED_GUARD"

# =========================================================
# Explicit exception list
# Any interface listed here is completely ignored
# =========================================================

set EXCEPTION_PORTS {
    "Gi1/0/1"
    "Gi1/0/2"
    "Gi1/0/48"
    "Te1/1/1"
    "Po1"
}

# =========================================================
# Description-based exception list
# If interface description contains any of these keywords,
# the interface will be skipped
# =========================================================

set DESCRIPTION_EXCLUDE_KEYWORDS {
    "UPLINK"
    "CORE"
    "DISTRIBUTION"
    "SERVER"
    "FIREWALL"
    "WLC"
    "WAN"
    "BACKBONE"
    "DO_NOT_TOUCH"
}