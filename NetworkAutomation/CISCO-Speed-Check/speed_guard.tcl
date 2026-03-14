namespace import ::cisco::eem::*
namespace import ::cisco::lib::*

# =========================================================
# Load external configuration
# =========================================================

set CONFIG_FILE "flash:/speed_guard_config.tcl"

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

# Register timer from config
::cisco::eem::event_register_timer watchdog time $WATCHDOG_TIME

# =========================================================
# Helpers
# =========================================================

proc trim {s} {
    regsub {^\s+} $s {} s
    regsub {\s+$} $s {} s
    return $s
}

proc in_list_exact {item lst} {
    expr {[lsearch -exact $lst $item] != -1}
}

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

proc log_msg {fd level msg} {
    global LOG_TAG
    set safe_msg "$LOG_TAG: $msg"
    catch {cli_exec $fd "send log $level \"$safe_msg\""}
}

# =========================================================
# Persistent state
# Format:
# iface|bad_count|good_count|script_shutdown
# =========================================================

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

# =========================================================
# Interface info helpers
# =========================================================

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

        # Physical ports and possibly port-channels if platform shows them
        if {![regexp {^(Fa|Gi|Te|Twe|Hu|Et|Po)[A-Za-z0-9/.\-]+$} $iface]} {
            continue
        }

        set m($iface) $raw
    }

    return [array get m]
}

proc parse_speed_from_status_line {line} {
    # Try to extract values like:
    # a-10, a-100, a-1000, 10, 100, 1000, 1G, 10G, a-1G, a-10G

    set fields [regexp -inline -all {\S+} $line]

    # First pass: prefer explicit M/G tokens and large plain numbers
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

    # Second pass: explicit 100 or 10 values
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

proc shutdown_interface {fd iface} {
    cli_exec $fd "configure terminal"
    cli_exec $fd "interface $iface"
    cli_exec $fd "shutdown"
    cli_exec $fd "end"
}

proc no_shutdown_interface {fd iface} {
    cli_exec $fd "configure terminal"
    cli_exec $fd "interface $iface"
    cli_exec $fd "no shutdown"
    cli_exec $fd "end"
}

# =========================================================
# Main
# =========================================================

proc main {} {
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

    array set cli [cli_open]
    set fd $cli(fd)

    cli_exec $fd "enable"

    array set state [load_state $STATE_FILE]
    array set status_map [get_interface_status_line_map $fd]

    foreach iface [lsort [array names status_map]] {

        if {$USE_MONITOR_REGEX} {
            if {![regexp $MONITOR_REGEX $iface]} {
                continue
            }
        }

        if {[in_list_exact $iface $EXCEPTION_PORTS]} {
            log_msg $fd 6 "Skipping $iface: in exception list"
            continue
        }

        set desc [get_interface_description $fd $iface]
        if {[contains_any_keyword $desc $DESCRIPTION_EXCLUDE_KEYWORDS]} {
            log_msg $fd 6 "Skipping $iface: description excluded ($desc)"
            continue
        }

        set line $status_map($iface)
        set speed [parse_speed_from_status_line $line]

        if {![info exists state($iface,bad)]}  { set state($iface,bad)  0 }
        if {![info exists state($iface,good)]} { set state($iface,good) 0 }
        if {![info exists state($iface,shut)]} { set state($iface,shut) 0 }

        lassign [get_admin_oper_status $fd $iface] admin_status oper_status

        if {$speed < 0} {
            if {$IGNORE_UNPARSEABLE_SPEED} {
                log_msg $fd 5 "No usable speed parsed on $iface; line='$line'; admin=$admin_status oper=$oper_status"
                continue
            } else {
                log_msg $fd 3 "Could not parse speed on $iface and IGNORE_UNPARSEABLE_SPEED=0; skipping"
                continue
            }
        }

        if {$speed < $SPEED_THRESHOLD} {
            incr state($iface,bad)
            set state($iface,good) 0

            log_msg $fd 5 "Bad sample on $iface: speed=${speed}Mbps threshold=${SPEED_THRESHOLD} bad_count=$state($iface,bad)/$BAD_THRESHOLD"

            if {$state($iface,bad) >= $BAD_THRESHOLD} {
                if {$admin_status ne "down"} {
                    if {[catch {shutdown_interface $fd $iface} err]} {
                        log_msg $fd 3 "Failed to shutdown $iface: $err"
                    } else {
                        set state($iface,shut) 1
                        log_msg $fd 4 "Interface $iface shut down after $state($iface,bad) consecutive bad checks; speed=${speed}Mbps"
                    }
                } else {
                    log_msg $fd 6 "Interface $iface already administratively down"
                }
            }
        } else {
            incr state($iface,good)
            set state($iface,bad) 0

            log_msg $fd 6 "Good sample on $iface: speed=${speed}Mbps good_count=$state($iface,good)/$GOOD_THRESHOLD"

            if {$state($iface,good) >= $GOOD_THRESHOLD} {
                set allow_reopen 1

                if {$ONLY_REOPEN_IF_SCRIPT_SHUT} {
                    if {$state($iface,shut) != 1} {
                        set allow_reopen 0
                    }
                }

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
            }
        }
    }

    if {![save_state $STATE_FILE [array get state]]} {
        log_msg $fd 3 "Failed to save persistent state to $STATE_FILE"
    }

    catch {cli_close $fd}
}

main