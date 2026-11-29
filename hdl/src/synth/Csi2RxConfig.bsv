package Csi2RxConfig;

import Csi2Rx :: *;

//build configuration of the tops, set by the Makefile variables of the same names
typedef `LANES MipiLanes;

Csi2RxCfg_t mipi_cfg = Csi2RxCfg_t {
    lp_filter:  `LP_FILTER,
    ms_cycles:  `ACLK_MHZ * 1000,
    axis_depth: `AXIS_DEPTH,
    taps:       `TAPS,
    stats:      `STATS == 1,
    debug:      `DEBUG == 1
};

endpackage
