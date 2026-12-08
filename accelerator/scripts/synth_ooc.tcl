# =============================================================================
# synth_ooc.tcl
# Out-of-context synthesis of one module, as in docs/synth_log.md
# (xck26-sfvc784-2LV-c, 10 ns clock). Prints the resource rows and WNS, and one
# "SUMMARY:" line that scripts/check.bat copies into vivado/checks/summary.txt.
# Owner: Michael
#
# Normally run through check.bat:   scripts\check.bat synth weight_mem RD_LAT=8
# Direct, from C:\chess\accelerator after settings64.bat:
#   vivado -mode batch -nojournal -nolog -source scripts/synth_ooc.tcl -tclargs <top> [NAME=VALUE ...]
# Reads rtl/common/accel_pkg.sv, then every .sv in rtl/core, rtl/sfu, rtl/io, and every
# .mem in rtl/sfu (ROM init files). Reports go to vivado/ooc/ (git-ignored).
# =============================================================================
if {[llength $argv] < 1} { puts "usage: -tclargs <top> \[NAME=VALUE ...\]"; exit 1 }
set top [lindex $argv 0]

# Parameters. cmd splits NAME=VALUE at "=" before Vivado sees it, so accept both
# "NAME=VALUE" and "NAME VALUE".
set gens {}
set rest [lrange $argv 1 end]
for {set i 0} {$i < [llength $rest]} {incr i} {
  set a [lindex $rest $i]
  if {[string first "=" $a] >= 0} {
    lappend gens $a
  } else {
    incr i
    if {$i >= [llength $rest]} { puts "SUMMARY: FAILED, parameter $a has no value"; exit 1 }
    lappend gens "$a=[lindex $rest $i]"
  }
}

set root [file normalize [file join [file dirname [info script]] ..]]
set out  [file join $root vivado ooc]
file mkdir $out

# Sources: the package first, then every RTL folder that has files
read_verilog -sv [file join $root rtl common accel_pkg.sv]
foreach d {core sfu io} {
  set f [glob -nocomplain [file join $root rtl $d *.sv]]
  if {[llength $f]} { read_verilog -sv $f }
}
set mems [glob -nocomplain [file join $root rtl sfu *.mem]]
if {[llength $mems]} { read_mem $mems }

set cmd [list synth_design -top $top -part xck26-sfvc784-2LV-c -mode out_of_context]
foreach g $gens { lappend cmd -generic $g }
puts "Running: $cmd"
# Startup failures on this machine: Vivado sometimes cannot read a Tcl file it needs as
# synth_design starts (its own install files, or its temp files under .Xil), before it reads
# any RTL. Two mitigations: run synthesis as one process (no parallel-synthesis helper), and
# retry a failure that happens in the first 2 minutes once, after 10 s. If that fails too,
# check.bat starts a fresh Vivado (a process that failed at startup tends to keep failing).
# Real RTL errors also fail fast, so they cost two extra quick tries.
set_param general.maxThreads 1
set tries 0
while 1 {
  incr tries
  set t0 [clock seconds]
  if {![catch {eval $cmd} err]} { break }
  set dt [expr {[clock seconds] - $t0}]
  if {$dt >= 120} {
    puts "SUMMARY: FAILED synth_design after $dt s, see the ERROR lines above"
    exit 1
  }
  if {$tries >= 2} {
    puts "SUMMARY: FAILED synth_design $tries times at startup, see the ERROR lines above"
    exit 1
  }
  puts "RETRY: synth_design failed after $dt s (try $tries of 2), waiting 10 s"
  after 10000
}
if {$tries > 1} { puts "NOTE: synth_design succeeded on try $tries" }

create_clock -period 10 -name clk [get_ports clk]
report_utilization     -file [file join $out ${top}_util.rpt]
report_timing_summary  -file [file join $out ${top}_timing.rpt]

# Human-readable rows, then one summary line
set util [report_utilization -return_string]
puts "==== $top $gens"
foreach line [split $util "\n"] {
  if {[regexp {^\|\s*(CLB LUTs|LUT as Memory|CLB Registers|DSPs|Block RAM Tile|URAM)} $line]} { puts $line }
}
proc row {util name} {
  if {[regexp "\\|\\s*${name}\\*?\\s*\\|\\s*(\[0-9.\]+)" $util -> v]} { return $v }
  return "?"
}
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
if {$wns eq ""} { set wns "none" }
puts "WNS (ns): $wns"
puts "SUMMARY: LUT=[row $util {CLB LUTs}] LUTRAM=[row $util {LUT as Memory}] FF=[row $util {CLB Registers}] DSP=[row $util DSPs] BRAM36=[row $util {Block RAM Tile}] URAM=[row $util URAM] WNS=$wns"
