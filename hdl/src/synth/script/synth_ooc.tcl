# Out-of-context utilization of the Verilog tops of make verilog (post opt_design), one report per top.
# vivado -mode batch -source synth_ooc.tcl -tclargs <verilog dir> <part> <front end top>
lassign $argv vdir part fe_top

foreach top [list $fe_top mkMipiCsi2RxBytes mkCsi2CoreTop] {
    close_project -quiet
    create_project -in_memory -part $part
    read_verilog [glob -directory $vdir *.v]
    synth_design -top $top -part $part -mode out_of_context
    # aclk 125 MHz, HS clock 400 MHz (800 Mb/s lanes), byte clock 100 MHz
    foreach {port period} {aclk 8.0 CLK 8.0 mipi_clk_p 2.5 byte_clk 10.0} {
        if {[llength [get_ports -quiet $port]]} { create_clock -period $period [get_ports $port] }
    }
    # aclk and the byte clock are asynchronous, the receiver crosses with synchronizers
    set phy_clocks [get_clocks -quiet -include_generated_clocks {mipi_clk_p byte_clk}]
    if {[llength $phy_clocks]} { set_clock_groups -asynchronous -group [get_clocks -include_generated_clocks aclk] -group $phy_clocks }
    opt_design
    report_utilization -file ${top}_util.rpt
    report_utilization -hierarchical -file ${top}_hier.rpt
    report_timing_summary -file ${top}_timing.rpt
}
