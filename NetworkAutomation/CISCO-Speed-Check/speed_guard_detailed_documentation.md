# Speed Guard for Cisco EEM Tcl — Detailed Technical Documentation

## 1. Overview

This solution is a **Cisco EEM Tcl policy** that runs periodically and checks interface negotiated speeds.

Its purpose is to enforce a minimum link speed policy:

- if an interface speed stays **below the configured threshold** for enough consecutive checks, the script administratively shuts the interface
- if the interface speed later returns to **threshold or above** for enough consecutive checks, the script can administratively re-enable it

The script supports:

- **explicit exception list**
- **description-based exclusion**
- **persistent state memory**
- **anti-flap logic**
- **syslog logging**
- **separate configuration file**

This version is intended to work on both:

- **access ports**
- **trunk ports**

Any port that must never be touched should therefore be protected using exceptions.

---

## 2. File Structure

### 2.1 Main script
`speed_guard_allports.tcl`

This file contains:

- config loading
- timer registration
- helper functions
- state load/save logic
- CLI parsing logic
- enforcement logic

### 2.2 Config file
`speed_guard_config.tcl`

This file contains:

- timer interval
- thresholds
- interface regex filters
- exception lists
- behavior toggles
- syslog tag

### 2.3 State file
`flash:/speed_guard_state.db`

This file is created and maintained automatically by the script. It stores per-interface counters and ownership state.

---

## 3. High-Level Execution Flow

Each periodic run follows this sequence:

1. load configuration from `speed_guard_config.tcl`
2. register watchdog timer
3. open CLI session
4. load previous state from the state database
5. run `show interfaces status`
6. build an interface-to-status-line map
7. iterate over interfaces
8. skip excluded interfaces
9. parse speed
10. update counters
11. decide whether to `shutdown` or `no shutdown`
12. save state back to flash
13. close CLI session

---

## 4. Main Script Documentation: `speed_guard_allports.tcl`

## 4.1 Namespaces

```tcl
namespace import ::cisco::eem::*
namespace import ::cisco::lib::*
```

### What this does
These import Cisco EEM Tcl namespaces so the script can use Cisco-provided commands such as:

- `cli_open`
- `cli_exec`
- `cli_close`

Without these imports, the script would not be able to interact with the Cisco CLI in the normal EEM Tcl way.

---

## 4.2 Config loading

```tcl
set CONFIG_FILE "flash:/speed_guard_config.tcl"
```

### Meaning
This defines the location of the external configuration file.

### Why this exists
Instead of hardcoding thresholds and exception lists in the main script, the script reads them from a separate file. This makes the logic reusable and keeps operational changes isolated.

```tcl
if {[catch {source $CONFIG_FILE} cfg_err]} {
    if {[catch {array set cli [cli_open]}]} {
        error "Failed to load config file ($CONFIG_FILE): $cfg_err"
    }
    set fd $cli(fd)
    catch {cli_exec $fd "enable"}
    catch {cli_exec $fd "send log 3 \"SPEED_GUARD: failed to load config file $CONFIG_FILE : $cfg_err\""}
    catch {cli_close $fd}
    error "Failed to load config file ($CONFIG_FILE): $cfg_err"
}
```

### What it does
This block attempts to load the config file with Tcl `source`.

#### `catch`
`catch` executes a command and prevents the script from crashing immediately if an error occurs.

Form:

```tcl
catch {some_command} result_variable
```

- if command succeeds → returns `0`
- if command fails → returns nonzero and stores the error text in `result_variable`

#### `source $CONFIG_FILE`
This executes the config file as Tcl code. That means all `set ...` lines in the config file become variables in the script.

#### If loading fails
The script:

1. tries to open a CLI session
2. logs a syslog error
3. exits with an error

### Why this is important
If the config file is missing or malformed, the script should not continue using undefined parameters.

---

## 4.3 Timer registration

```tcl
::cisco::eem::event_register_timer watchdog time $WATCHDOG_TIME
```

### Meaning
This registers the policy as a **watchdog timer** policy.

The script runs every `WATCHDOG_TIME` seconds.

### Example
If config contains:

```tcl
set WATCHDOG_TIME 60
```

then the script runs every 60 seconds.

### Why it is after config loading
Because the timer interval is not hardcoded; it comes from the external config file.

---

## 5. Helper Functions

## 5.1 `trim`

```tcl
proc trim {s} {
    regsub {^\s+} $s {} s
    regsub {\s+$} $s {} s
    return $s
}
```

### Purpose
Removes leading and trailing whitespace from a string.

### Inputs
- `s` → string

### Output
- trimmed string

### How it works
Uses `regsub` twice:

- `^\s+` → remove whitespace at beginning
- `\s+$` → remove whitespace at end

### Why used
CLI output usually contains extra spaces and newlines. This helper normalizes lines before parsing.

---

## 5.2 `in_list_exact`

```tcl
proc in_list_exact {item lst} {
    expr {[lsearch -exact $lst $item] != -1}
}
```

### Purpose
Checks whether a value exists in a Tcl list.

### Inputs
- `item` → value to search
- `lst` → list

### Output
- `1` if found
- `0` if not found

### How it works
- `lsearch -exact` searches list for exact match
- returns index if found
- returns `-1` if not found

### Why used
Used for checking whether an interface is in the explicit exception list.

---

## 5.3 `contains_any_keyword`

```tcl
proc contains_any_keyword {text keywords} {
    set up_text [string toupper $text]
    foreach kw $keywords {
        if {$kw eq ""} {
            continue
        }
        if {[string first [string toupper $kw] $up_text] != -1} {
            return 1
        }
    }
    return 0
}
```

### Purpose
Checks whether a text contains any keyword from a list, case-insensitively.

### Inputs
- `text` → interface description
- `keywords` → list of exclusion keywords

### Output
- `1` if any keyword appears
- `0` otherwise

### How it works
1. converts the full text to uppercase
2. iterates over keywords
3. converts each keyword to uppercase
4. uses `string first` to check substring existence

### Why used
This supports **description-based interface skipping**.

Example:
If description is:

```text
UPLINK TO CORE
```

and keyword list contains `UPLINK`, the function returns `1`.

---

## 5.4 `log_msg`

```tcl
proc log_msg {fd level msg} {
    global LOG_TAG
    set safe_msg "$LOG_TAG: $msg"
    catch {cli_exec $fd "send log $level \"$safe_msg\""}
}
```

### Purpose
Writes a syslog message from the script.

### Inputs
- `fd` → CLI session file descriptor
- `level` → syslog severity
- `msg` → log message text

### Output
No direct returned business value; sends log entry.

### Uses
- exception skip logs
- bad sample logs
- good sample logs
- shutdown/no shutdown logs
- error logs

### About `level`
Cisco `send log` accepts numeric syslog severities. Common ones here:

- `3` → error
- `4` → warning
- `5` → notification
- `6` → informational

### Why wrapped in `catch`
Logging failure should not crash the policy.

---

## 6. Persistent State Functions

The script needs memory across executions. Without this, it could not know:

- how many bad checks already happened
- how many good checks already happened
- whether the script itself shut a port

## 6.1 `load_state`

```tcl
proc load_state {statefile} {
    array set state {}

    if {[catch {file exists $statefile} exists_result]} {
        return [array get state]
    }

    if {!$exists_result} {
        return [array get state]
    }

    if {[catch {open $statefile r} f]} {
        return [array get state]
    }

    while {[gets $f line] >= 0} {
        set line [trim $line]
        if {$line eq ""} {
            continue
        }

        set parts [split $line "|"]
        if {[llength $parts] != 4} {
            continue
        }

        set iface [lindex $parts 0]
        set bad   [lindex $parts 1]
        set good  [lindex $parts 2]
        set shut  [lindex $parts 3]

        set state($iface,bad)  $bad
        set state($iface,good) $good
        set state($iface,shut) $shut
    }

    close $f
    return [array get state]
}
```

### Purpose
Reads the persistent state file and reconstructs state counters into a Tcl array.

### Input
- `statefile` → path to database file

### Output
- returns Tcl array as key/value list

### Internal format
The state file contains lines like:

```text
Gi1/0/10|2|0|0
```

Meaning:

- iface = `Gi1/0/10`
- bad_count = `2`
- good_count = `0`
- script_shutdown = `0`

### Stored array keys
For interface `Gi1/0/10`, these keys are created:

- `state(Gi1/0/10,bad)`
- `state(Gi1/0/10,good)`
- `state(Gi1/0/10,shut)`

### Why it returns `[array get state]`
Tcl procedures do not directly return arrays as arrays. So it returns a flat key/value list, and the caller recreates the array using:

```tcl
array set state [load_state $STATE_FILE]
```

---

## 6.2 `save_state`

```tcl
proc save_state {statefile state_kv_list} {
    array set state $state_kv_list

    if {[catch {open $statefile w} f]} {
        return 0
    }

    set ifaces {}
    foreach key [array names state] {
        set iface [lindex [split $key ","] 0]
        if {[lsearch -exact $ifaces $iface] == -1} {
            lappend ifaces $iface
        }
    }

    foreach iface [lsort $ifaces] {
        set bad  0
        set good 0
        set shut 0

        if {[info exists state($iface,bad)]}  { set bad  $state($iface,bad) }
        if {[info exists state($iface,good)]} { set good $state($iface,good) }
        if {[info exists state($iface,shut)]} { set shut $state($iface,shut) }

        puts $f "$iface|$bad|$good|$shut"
    }

    close $f
    return 1
}
```

### Purpose
Writes the current per-interface state back to the persistent database file.

### Input
- `statefile` → path of DB file
- `state_kv_list` → array contents as flat key/value list

### Output
- `1` on success
- `0` on failure

### Important behavior
The function rebuilds a unique list of interfaces from array keys, then writes one line per interface.

### Why it matters
This allows the script to remember anti-flap counters across periodic runs.

---

## 7. Interface Information Functions

## 7.1 `get_interface_description`

```tcl
proc get_interface_description {fd iface} {
    set desc ""

    if {[catch {cli_exec $fd "show interfaces description | include ^$iface\\s"} out]} {
        return $desc
    }

    foreach line [split $out "\n"] {
        set line [trim $line]
        if {$line eq ""} {
            continue
        }

        set fields [regexp -inline -all {\S+} $line]
        if {[llength $fields] >= 4} {
            set desc [join [lrange $fields 3 end] " "]
            break
        }
    }

    return $desc
}
```

### Purpose
Gets an interface description string.

### Input
- `fd` → CLI descriptor
- `iface` → interface name

### Output
- description text
- empty string if none found or command fails

### How it works
1. runs a CLI command filtering to the interface
2. tokenizes the line
3. joins tokens from field 4 onward as description

### Why used
For description-based exclusion.

### Caveat
CLI formats can differ by platform. This parser assumes `show interfaces description` output is reasonably standard.

---

## 7.2 `get_interface_status_line_map`

```tcl
proc get_interface_status_line_map {fd} {
    array set m {}

    if {[catch {cli_exec $fd "show interfaces status"} output]} {
        return [array get m]
    }

    foreach line [split $output "\n"] {
        set raw [trim $line]
        if {$raw eq ""} {
            continue
        }

        set fields [regexp -inline -all {\S+} $raw]
        if {[llength $fields] < 1} {
            continue
        }

        set iface [lindex $fields 0]

        if {![regexp {^(Fa|Gi|Te|Twe|Hu|Et|Po)[A-Za-z0-9/.\-]+$} $iface]} {
            continue
        }

        set m($iface) $raw
    }

    return [array get m]
}
```

### Purpose
Builds a mapping of interface name → raw status line from `show interfaces status`.

### Output example
For one interface:

```tcl
m(Gi1/0/10) = "Gi1/0/10 connected 1 a-full a-1000 10/100/1000BaseTX"
```

### Why this exists
The script needs the raw line to parse speed.

### Filtering logic
Only interfaces whose first token matches patterns like:

- `Fa...`
- `Gi...`
- `Te...`
- `Po...`

are included.

### Why returns array as list
Same Tcl reason as state handling.

---

## 7.3 `parse_speed_from_status_line`

```tcl
proc parse_speed_from_status_line {line} {
    set fields [regexp -inline -all {\S+} $line]

    foreach tok $fields {
        set t [string toupper $tok]
        regsub {^A-} $t {} t

        if {$t eq "AUTO" || $t eq "--" || $t eq "N/A"} {
            continue
        }

        if {[regexp {^([0-9]+)G$} $t -> n]} {
            return [expr {$n * 1000}]
        }

        if {[regexp {^([0-9]+)M$} $t -> n]} {
            return $n
        }

        if {[regexp {^([0-9]+)$} $t -> n]} {
            if {$n >= 1000} {
                return $n
            }
        }
    }

    foreach tok $fields {
        set t [string toupper $tok]
        regsub {^A-} $t {} t

        if {[regexp {^([0-9]+)$} $t -> n]} {
            if {$n == 10 || $n == 100} {
                return $n
            }
        }
    }

    return -1
}
```

### Purpose
Extracts negotiated speed from a `show interfaces status` line.

### Input
- raw line from status command

### Output
- integer Mbps
- `-1` if unparseable

### Supported forms
It tries to understand tokens like:

- `a-10`
- `a-100`
- `a-1000`
- `10`
- `100`
- `1000`
- `1G`
- `10G`
- `a-1G`
- `a-10G`

### Parsing logic
Two-pass approach:

#### Pass 1
Prefer explicit and larger speeds:

- `1G` → 1000
- `10G` → 10000
- `1000` → 1000

#### Pass 2
If no large speed found, allow:

- `10`
- `100`

### Why two passes
This avoids accidentally preferring unrelated small numeric tokens before a real speed token.

### Caveat
CLI formats vary. If your platform displays speed differently, this function may need adjustment.

---

## 7.4 `get_admin_oper_status`

```tcl
proc get_admin_oper_status {fd iface} {
    set admin "unknown"
    set oper  "unknown"

    if {[catch {cli_exec $fd "show interface $iface | include line protocol|$iface is"} out]} {
        return [list $admin $oper]
    }

    foreach line [split $out "\n"] {
        set line [trim $line]

        if {[regexp {administratively down} $line]} {
            set admin "down"
        } elseif {[regexp {\bis up\b} $line]} {
            if {$admin eq "unknown"} {
                set admin "up"
            }
        }

        if {[regexp {line protocol is up} $line]} {
            set oper "up"
        } elseif {[regexp {line protocol is down} $line]} {
            set oper "down"
        }
    }

    return [list $admin $oper]
}
```

### Purpose
Determines admin status and operational status of an interface.

### Output
Returns two values:

- `admin`
- `oper`

Possible values:

- `up`
- `down`
- `unknown`

### Why needed
Before shutting or reopening, the script needs to know whether the port is already admin down.

### Example use
Caller uses:

```tcl
lassign [get_admin_oper_status $fd $iface] admin_status oper_status
```

`lassign` splits returned list into variables.

---

## 7.5 `shutdown_interface`

```tcl
proc shutdown_interface {fd iface} {
    cli_exec $fd "configure terminal"
    cli_exec $fd "interface $iface"
    cli_exec $fd "shutdown"
    cli_exec $fd "end"
}
```

### Purpose
Administratively disables an interface.

### Why wrapped as separate function
Encapsulates CLI sequence in one place. Easier to maintain.

---

## 7.6 `no_shutdown_interface`

```tcl
proc no_shutdown_interface {fd iface} {
    cli_exec $fd "configure terminal"
    cli_exec $fd "interface $iface"
    cli_exec $fd "no shutdown"
    cli_exec $fd "end"
}
```

### Purpose
Administratively enables an interface.

---

## 8. Main Enforcement Function

## 8.1 `main`

```tcl
proc main {} {
```

This is the core procedure that performs one full monitoring-and-enforcement cycle.

### Global variables used by `main`

```tcl
global STATE_FILE
global SPEED_THRESHOLD
global BAD_THRESHOLD
global GOOD_THRESHOLD
global USE_MONITOR_REGEX
global MONITOR_REGEX
global EXCEPTION_PORTS
global DESCRIPTION_EXCLUDE_KEYWORDS
global ONLY_REOPEN_IF_SCRIPT_SHUT
global IGNORE_UNPARSEABLE_SPEED
```

### Why `global` is needed
Variables defined in the config file are in the global namespace. Procedures need `global` declarations to access them.

---

## 8.2 CLI session open

```tcl
array set cli [cli_open]
set fd $cli(fd)

cli_exec $fd "enable"
```

### Purpose
Opens CLI session and obtains handle.

### `cli_open`
Returns a Tcl key/value list which is converted into array `cli`.

Important entry:

- `cli(fd)` → session descriptor

That descriptor is then used in `cli_exec`.

---

## 8.3 Load state and interface status

```tcl
array set state [load_state $STATE_FILE]
array set status_map [get_interface_status_line_map $fd]
```

### Meaning
- `state` now contains remembered counters
- `status_map` contains current raw status lines

---

## 8.4 Interface loop

```tcl
foreach iface [lsort [array names status_map]] {
```

### Purpose
Processes each discovered interface one by one.

### Why `lsort`
Provides deterministic ordering.

---

## 8.5 Regex filtering

```tcl
if {$USE_MONITOR_REGEX} {
    if {![regexp $MONITOR_REGEX $iface]} {
        continue
    }
}
```

### Purpose
Optionally limit which interfaces are monitored.

### `continue`
Skips current loop iteration and moves to next interface.

### Example
If `MONITOR_REGEX` is:

```tcl
^Gi1/0/[0-9]+$
```

then only those interfaces are monitored.

---

## 8.6 Explicit exception list check

```tcl
if {[in_list_exact $iface $EXCEPTION_PORTS]} {
    log_msg $fd 6 "Skipping $iface: in exception list"
    continue
}
```

### Purpose
Never touch listed interfaces.

### Typical use
Protect:

- uplinks
- trunks
- Po interfaces
- WAN ports
- critical management ports

---

## 8.7 Description-based exclusion

```tcl
set desc [get_interface_description $fd $iface]
if {[contains_any_keyword $desc $DESCRIPTION_EXCLUDE_KEYWORDS]} {
    log_msg $fd 6 "Skipping $iface: description excluded ($desc)"
    continue
}
```

### Purpose
Skip interfaces whose descriptions contain protected keywords.

### Why useful
Operationally easier than updating explicit exception list for every port.

---

## 8.8 Parse speed

```tcl
set line $status_map($iface)
set speed [parse_speed_from_status_line $line]
```

### Result
`speed` becomes Mbps integer or `-1`.

---

## 8.9 Initialize missing state

```tcl
if {![info exists state($iface,bad)]}  { set state($iface,bad)  0 }
if {![info exists state($iface,good)]} { set state($iface,good) 0 }
if {![info exists state($iface,shut)]} { set state($iface,shut) 0 }
```

### Purpose
Ensures every interface has counters even if not yet present in DB.

### State fields
- `bad` → consecutive bad samples
- `good` → consecutive good samples
- `shut` → whether script owns shutdown state

---

## 8.10 Get admin and operational status

```tcl
lassign [get_admin_oper_status $fd $iface] admin_status oper_status
```

### Result
Two variables:

- `admin_status`
- `oper_status`

---

## 8.11 Unparseable speed handling

```tcl
if {$speed < 0} {
    if {$IGNORE_UNPARSEABLE_SPEED} {
        log_msg $fd 5 "No usable speed parsed on $iface; line='$line'; admin=$admin_status oper=$oper_status"
        continue
    } else {
        log_msg $fd 3 "Could not parse speed on $iface and IGNORE_UNPARSEABLE_SPEED=0; skipping"
        continue
    }
}
```

### Purpose
Defines what happens if speed cannot be extracted.

### Current behavior
In both branches, the interface is skipped. Difference is only log severity/message intent.

### Note
This variable currently affects logging semantics more than enforcement behavior.

---

## 9. Bad-Speed Path

```tcl
if {$speed < $SPEED_THRESHOLD} {
    incr state($iface,bad)
    set state($iface,good) 0
```

### Meaning
If current speed is below threshold:

- increment bad counter
- reset good counter

### `incr`
Adds 1 to integer variable.

### Log bad sample

```tcl
log_msg $fd 5 "Bad sample on $iface: speed=${speed}Mbps threshold=${SPEED_THRESHOLD} bad_count=$state($iface,bad)/$BAD_THRESHOLD"
```

### Threshold enforcement

```tcl
if {$state($iface,bad) >= $BAD_THRESHOLD} {
```

Once bad sample count reaches configured threshold, shutdown logic is allowed.

### Avoid redundant shutdown

```tcl
if {$admin_status ne "down"} {
```

No need to issue `shutdown` if interface is already administratively down.

### Perform shutdown

```tcl
if {[catch {shutdown_interface $fd $iface} err]} {
    log_msg $fd 3 "Failed to shutdown $iface: $err"
} else {
    set state($iface,shut) 1
    log_msg $fd 4 "Interface $iface shut down after $state($iface,bad) consecutive bad checks; speed=${speed}Mbps"
}
```

### Important part
If shutdown succeeds:

```tcl
set state($iface,shut) 1
```

This marks that **the script owns the shutdown**.

That ownership is important later when deciding whether to reopen.

---

## 10. Good-Speed Path

```tcl
} else {
    incr state($iface,good)
    set state($iface,bad) 0
```

### Meaning
If speed is acceptable:

- increment good counter
- reset bad counter

### Log good sample

```tcl
log_msg $fd 6 "Good sample on $iface: speed=${speed}Mbps good_count=$state($iface,good)/$GOOD_THRESHOLD"
```

### Reopen threshold

```tcl
if {$state($iface,good) >= $GOOD_THRESHOLD} {
```

Only after enough consecutive good samples is reopening considered. This is anti-flap protection.

### Ownership protection

```tcl
set allow_reopen 1

if {$ONLY_REOPEN_IF_SCRIPT_SHUT} {
    if {$state($iface,shut) != 1} {
        set allow_reopen 0
    }
}
```

### Purpose
Prevents script from reopening ports it did not shut.

### Why important
Suppose an admin manually shut a port. Without this check, the script might `no shutdown` it unexpectedly.

### Reopen logic

```tcl
if {$allow_reopen} {
    if {$admin_status eq "down"} {
        if {[catch {no_shutdown_interface $fd $iface} err]} {
            log_msg $fd 3 "Failed to no shutdown $iface: $err"
        } else {
            set state($iface,shut) 0
            log_msg $fd 4 "Interface $iface brought up after $state($iface,good) consecutive good checks; speed=${speed}Mbps"
        }
    } else {
        if {$state($iface,shut) == 1} {
            set state($iface,shut) 0
        }
    }
} else {
    log_msg $fd 6 "Good speed on $iface but not reopening because script did not own shutdown state"
}
```

### Cases

#### Case 1: allowed and admin down
Perform `no shutdown`, clear ownership.

#### Case 2: allowed but interface already admin up
No action needed. But if `state(...,shut)` still says 1, clear it.

#### Case 3: not allowed
Log and do nothing.

---

## 11. State Save and Cleanup

```tcl
if {![save_state $STATE_FILE [array get state]]} {
    log_msg $fd 3 "Failed to save persistent state to $STATE_FILE"
}

catch {cli_close $fd}
```

### Purpose
- write current state to flash
- close CLI session safely

### Why `catch` on close
Session-close failure should not crash the whole policy.

### Final call

```tcl
main
```

This starts one execution cycle.

---

## 12. Config File Documentation: `speed_guard_config.tcl`

This file defines all tunables used by the main script.

## 12.1 `WATCHDOG_TIME`

```tcl
set WATCHDOG_TIME 60
```

### Meaning
Execution period in seconds.

### Example values
- `30` → every 30 seconds
- `60` → every 60 seconds
- `300` → every 5 minutes

### Effect
Directly used by `event_register_timer watchdog`.

---

## 12.2 `STATE_FILE`

```tcl
set STATE_FILE "flash:/speed_guard_state.db"
```

### Meaning
File path used to store persistent counters and shutdown ownership.

---

## 12.3 `SPEED_THRESHOLD`

```tcl
set SPEED_THRESHOLD 1000
```

### Meaning
Minimum acceptable speed in Mbps.

### Examples
- `1000` → require at least 1G
- `2500` → require at least 2.5G
- `10000` → require at least 10G

### Logic impact
If `speed < SPEED_THRESHOLD`, interface gets a bad sample.

---

## 12.4 `BAD_THRESHOLD`

```tcl
set BAD_THRESHOLD 3
```

### Meaning
Number of consecutive bad samples required before shutdown.

### Example
With 60-second timer:

- `3` means about 3 minutes of continuous bad readings before shutdown

---

## 12.5 `GOOD_THRESHOLD`

```tcl
set GOOD_THRESHOLD 2
```

### Meaning
Number of consecutive good samples required before `no shutdown`.

### Example
With 60-second timer:

- `2` means about 2 minutes of continuous good readings before reopen

---

## 12.6 `USE_MONITOR_REGEX`

```tcl
set USE_MONITOR_REGEX 1
```

### Meaning
Enables/disables regex-based interface filtering.

### Values
- `1` → enable filtering
- `0` → monitor all parsed interfaces

---

## 12.7 `MONITOR_REGEX`

```tcl
set MONITOR_REGEX {^(Fa|Gi|Te|Twe|Hu|Et|Po)[A-Za-z0-9/.\-]+$}
```

### Meaning
Pattern that determines which interface names are eligible.

### Examples
Only Gigabit interfaces:

```tcl
set MONITOR_REGEX {^Gi}
```

Only `Gi1/0/x` interfaces:

```tcl
set MONITOR_REGEX {^Gi1/0/[0-9]+$}
```

### Why useful
Lets you scope enforcement.

---

## 12.8 `ONLY_REOPEN_IF_SCRIPT_SHUT`

```tcl
set ONLY_REOPEN_IF_SCRIPT_SHUT 1
```

### Meaning
When enabled, only reopen interfaces previously shut by this script.

### Recommended value
`1`

### Reason
Prevents interfering with administrator-driven shutdowns.

---

## 12.9 `IGNORE_UNPARSEABLE_SPEED`

```tcl
set IGNORE_UNPARSEABLE_SPEED 1
```

### Meaning
If speed cannot be parsed, skip that interface.

### Recommended value
`1`

### Why
CLI formatting varies, so safe default is “do nothing if unsure”.

---

## 12.10 `LOG_TAG`

```tcl
set LOG_TAG "SPEED_GUARD"
```

### Meaning
Prefix added to syslog messages.

### Example log line
`SPEED_GUARD: Bad sample on Gi1/0/10 ...`

---

## 12.11 `EXCEPTION_PORTS`

```tcl
set EXCEPTION_PORTS {
    "Gi1/0/1"
    "Gi1/0/2"
    "Gi1/0/48"
    "Te1/1/1"
    "Po1"
}
```

### Meaning
Exact interface names that should never be touched.

### Use cases
- trunk uplinks
- core links
- port-channels
- WAN handoff
- management links
- sensitive industrial links

### Matching type
Exact string match only.

---

## 12.12 `DESCRIPTION_EXCLUDE_KEYWORDS`

```tcl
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
```

### Meaning
If any keyword appears in interface description, that interface is skipped.

### Why useful
You can operationally mark protected ports via descriptions instead of only explicit names.

---

## 13. State Model Explanation

Each interface tracks three values:

### 13.1 `bad`
Consecutive number of samples where speed is below threshold.

### 13.2 `good`
Consecutive number of samples where speed is at or above threshold.

### 13.3 `shut`
Whether this script previously shut the interface.

### Values
- `0` → no
- `1` → yes

---

## 14. Anti-Flap Logic

Port flapping in this context means:

- bad speed detected
- interface shut
- speed improves briefly
- interface reopened
- speed drops again
- interface shut again

To reduce that, the script uses **hysteresis-like counters**:

- multiple bad samples required before shutdown
- multiple good samples required before reopen

This prevents reactions to one transient reading.

---

## 15. Example Behavior Timeline

Assume:

```tcl
WATCHDOG_TIME   = 60
SPEED_THRESHOLD = 1000
BAD_THRESHOLD   = 3
GOOD_THRESHOLD  = 2
```

And interface `Gi1/0/10` has these observed speeds over time:

- run 1 → 100
- run 2 → 100
- run 3 → 100
- run 4 → 1000
- run 5 → 1000

### Run 1
- bad = 1
- no shutdown yet

### Run 2
- bad = 2
- no shutdown yet

### Run 3
- bad = 3
- threshold reached
- interface shutdown
- shut = 1

### Run 4
- good = 1
- no reopen yet

### Run 5
- good = 2
- reopen threshold reached
- `no shutdown`
- shut = 0

---

## 16. Tcl Language Constructs Used in the Script

### 16.1 `set`
Assigns a variable.

```tcl
set SPEED_THRESHOLD 1000
```

### 16.2 `proc`
Defines a function/procedure.

```tcl
proc trim {s} {
    ...
}
```

### 16.3 `if`
Conditional logic.

```tcl
if {$speed < $SPEED_THRESHOLD} {
    ...
}
```

### 16.4 `foreach`
Iterates through a list.

```tcl
foreach iface [lsort [array names status_map]] {
    ...
}
```

### 16.5 `catch`
Executes a command and captures errors instead of aborting immediately.

```tcl
catch {cli_exec $fd "..."} err
```

### 16.6 `array set`
Loads key/value pairs into an array.

```tcl
array set state [load_state $STATE_FILE]
```

### 16.7 `array names`
Returns list of array keys.

```tcl
array names state
```

### 16.8 `info exists`
Checks whether a variable or array element exists.

```tcl
info exists state($iface,bad)
```

### 16.9 `regexp`
Regex matching.

```tcl
regexp $MONITOR_REGEX $iface
```

### 16.10 `regsub`
Regex substitution.

```tcl
regsub {^A-} $t {} t
```

Used here to remove `a-` prefix from speed tokens.

### 16.11 `split`
Splits a string into list by delimiter.

```tcl
split $line "|"
```

### 16.12 `join`
Joins list elements into one string.

```tcl
join [lrange $fields 3 end] " "
```

### 16.13 `lindex`
Gets one item from a list.

```tcl
lindex $parts 0
```

### 16.14 `llength`
Returns list length.

```tcl
llength $parts
```

### 16.15 `lsearch`
Searches for value in a list.

```tcl
lsearch -exact $lst $item
```

### 16.16 `lassign`
Assigns returned list items to variables.

```tcl
lassign [get_admin_oper_status $fd $iface] admin_status oper_status
```

### 16.17 `continue`
Skips to next loop iteration.

```tcl
continue
```

### 16.18 `return`
Returns a value from a function.

```tcl
return $desc
```

### 16.19 `incr`
Increments integer variable by 1.

```tcl
incr state($iface,bad)
```

### 16.20 `global`
Makes global variables accessible inside a procedure.

```tcl
global SPEED_THRESHOLD
```

---

## 17. Design Decisions and Why They Were Chosen

### 17.1 Separate config file
Chosen so operations staff can change policy without editing core logic.

### 17.2 Persistent file-based state
Chosen because periodic EEM runs do not naturally remember prior counters.

### 17.3 Ownership-based reopen
Chosen to avoid reopening admin-disabled ports.

### 17.4 Description-based exclusion
Chosen to simplify operational safeguards.

### 17.5 Conservative behavior on parse failure
Chosen because uncertain parsing should not cause destructive actions.

---

## 18. Known Limitations

### 18.1 CLI parsing is platform-dependent
`show interfaces status` formatting varies by Cisco family and software train.

### 18.2 Description parsing can vary
`show interfaces description` output may differ slightly.

### 18.3 Port-channel semantics vary
Some platforms expose port-channel data differently.

### 18.4 Unparseable speeds are skipped
If your switch format is unusual, some interfaces may never be evaluated until parser is adjusted.

---

## 19. Recommended Operational Practices

Because this script can act on trunk ports too:

- keep a strong `EXCEPTION_PORTS` list
- use description keywords like `DO_NOT_TOUCH`
- test on limited interfaces first
- inspect `show interfaces status` output on your exact model
- review logs frequently after first deployment

---

## 20. Suggested Enhancement Ideas

If you want to evolve this design later, common next steps are:

- separate thresholds for trunk vs access ports
- separate exception lists by category
- support custom per-port thresholds
- support whitelist mode instead of broad regex
- use `show interfaces switchport` for mode-aware logic
- store timestamps in the state file
- add dry-run mode for safe testing

---

## 21. Quick Reference Summary

### Main action logic
- speed < threshold → bad++
- speed >= threshold → good++
- bad threshold reached → `shutdown`
- good threshold reached → `no shutdown` only if allowed

### Protection layers
- regex filter
- explicit exception list
- description-based skip
- only reopen if script owned shutdown
- skip unparseable speed

### Persistent memory
Stored in:

- `flash:/speed_guard_state.db`
