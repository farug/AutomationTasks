# Speed Guard for Cisco EEM Tcl

## Purpose

This solution periodically checks Cisco switch interfaces and enforces a minimum negotiated speed.

Behavior:
- if speed is below the configured threshold, the interface accumulates bad samples
- after enough consecutive bad samples, the interface is shut down
- if speed returns to threshold or above, the interface accumulates good samples
- after enough consecutive good samples, the interface is brought back up

This version can operate on both access ports and trunk ports.

---

## Files

You need these files on the switch:

- `flash:/speed_guard_allports.tcl`
- `flash:/speed_guard_config.tcl`

The script also creates:

- `flash:/speed_guard_state.db`

---

## File roles

### speed_guard_allports.tcl
Main logic:
- loads the config file
- parses interface status
- applies thresholds
- shuts and reopens ports
- writes persistent state
- sends syslog logs

### speed_guard_config.tcl
Operational configuration:
- watchdog timer
- thresholds
- regex filter
- exception lists
- description-based exclusions
- log tag
- reopen behavior

### speed_guard_state.db
Persistent state memory:
- bad counters
- good counters
- whether the script shut the port

This file lets the script remember previous samples across runs.

---

## Configuration parameters

### Watchdog interval

In `speed_guard_config.tcl`:

set WATCHDOG_TIME 60

Meaning:
- run every 60 seconds

Examples:
- 30 seconds -> `set WATCHDOG_TIME 30`
- 300 seconds -> `set WATCHDOG_TIME 300`

---

### Speed threshold

set SPEED_THRESHOLD 1000

Ports below this value are treated as bad.

Examples:
- `1000` = require at least 1 Gbps
- `2500` = require at least 2.5 Gbps
- `10000` = require at least 10 Gbps

---

### Flapping protection

set BAD_THRESHOLD 3
set GOOD_THRESHOLD 2

Meaning with a 60-second timer:
- 3 consecutive bad readings -> shutdown after about 3 minutes
- 2 consecutive good readings -> reopen after about 2 minutes

This avoids immediate reactions to one transient reading.

---

### Interface filter

set USE_MONITOR_REGEX 1
set MONITOR_REGEX {^(Fa|Gi|Te|Twe|Hu|Et|Po)[A-Za-z0-9/.\-]+$}

Only matching interfaces are monitored.

Examples:
- only GigabitEthernet:
  `set MONITOR_REGEX {^Gi}`
- only `Gi1/0/x`:
  `set MONITOR_REGEX {^Gi1/0/[0-9]+$}`

---

### Reopen ownership protection

set ONLY_REOPEN_IF_SCRIPT_SHUT 1

If enabled, the script only performs `no shutdown` on ports that it previously shut itself.

Recommended value:
- `1`

This avoids reopening ports that an administrator intentionally disabled.

---

### Unparseable speed behavior

set IGNORE_UNPARSEABLE_SPEED 1

If the script cannot parse a usable speed from CLI output, it skips the port and logs the event.

Recommended value:
- `1`

---

## Exception list

### Explicit interface exceptions

In `speed_guard_config.tcl`:

set EXCEPTION_PORTS {
    "Gi1/0/1"
    "Gi1/0/2"
    "Gi1/0/48"
    "Te1/1/1"
    "Po1"
}

Any interface in this list is completely ignored.

Typical candidates:
- critical trunks
- uplinks
- core/distribution links
- port-channels
- WAN links
- firewall links
- management interfaces

---

### Description-based exceptions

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

If interface description contains any of these strings, the interface is skipped.

Example description:
- `UPLINK TO CORE SW1`
- `DO_NOT_TOUCH ISP HANDOFF`

Those interfaces will be ignored.

---

## Persistent state memory

The script stores state in:

`flash:/speed_guard_state.db`

Format per line:

`iface|bad_count|good_count|script_shutdown`

Example:

`Gi1/0/10|2|0|0`

Meaning:
- interface = Gi1/0/10
- bad_count = 2
- good_count = 0
- script_shutdown = 0

Another example:

`Gi1/0/20|0|2|1`

Meaning:
- 2 consecutive good samples
- this interface had previously been shut by the script

---

## Syslog logging

Logs are sent with:

set LOG_TAG "SPEED_GUARD"

Check them with:

show logging | include SPEED_GUARD

Typical logs:
- config load failure
- interface skipped due to exception list
- interface skipped due to description match
- bad sample detected
- good sample detected
- interface shut down
- interface reopened
- state save failure

---

## Installation

### 1. Copy files to flash

Example with TFTP:

copy tftp://<server-ip>/speed_guard_allports.tcl flash:/speed_guard_allports.tcl
copy tftp://<server-ip>/speed_guard_config.tcl flash:/speed_guard_config.tcl

Example with SCP:

copy scp://user@<server-ip>/speed_guard_allports.tcl flash:/speed_guard_allports.tcl
copy scp://user@<server-ip>/speed_guard_config.tcl flash:/speed_guard_config.tcl

---

### 2. Configure EEM user policy directory

conf t
 event manager directory user policy "flash:/"
end

---

### 3. Register the policy

conf t
 event manager policy speed_guard_allports.tcl type user
end

---

### 4. Save configuration

write memory

---

## Verification

### Check policy registration

show event manager policy registered

### Check logs

show logging | include SPEED_GUARD

### Check state file

more flash:/speed_guard_state.db

### Check config file

more flash:/speed_guard_config.tcl

---

## Removal

Remove policy:

conf t
 no event manager policy speed_guard_allports.tcl type user
end

Delete state file if desired:

delete flash:/speed_guard_state.db

Delete scripts if desired:

delete flash:/speed_guard_allports.tcl
delete flash:/speed_guard_config.tcl

---

## Operational recommendations

1. Start with conservative thresholds.
2. Put all critical uplinks and trunks in `EXCEPTION_PORTS` first.
3. Also use clear interface descriptions such as `UPLINK`, `CORE`, or `DO_NOT_TOUCH`.
4. Test on a small port set before broader deployment.
5. Review:
   - `show interfaces status`
   - `show interfaces description`
   - `show logging | include SPEED_GUARD`

---

## Known caveats

- CLI formatting can differ across Cisco platforms and software versions.
- `show interfaces status` parsing may need small adjustments on some models.
- Some platforms may display speed tokens differently.
- If an interface never shows a parseable speed token, it will be skipped.

---

## Suggested first edits

A cautious starting config might be:

set WATCHDOG_TIME 60
set SPEED_THRESHOLD 1000
set BAD_THRESHOLD 5
set GOOD_THRESHOLD 3

And a strong exception list such as:

set EXCEPTION_PORTS {
    "Gi1/0/1"
    "Gi1/0/2"
    "Gi1/0/47"
    "Gi1/0/48"
    "Te1/1/1"
    "Po1"
}