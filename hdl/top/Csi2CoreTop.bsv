package Csi2CoreTop;

import FIFOF :: *;
import Vector :: *;

import BlueMipi :: *;
import Csi2RxConfig :: *;

//the bare packet core with its output drained every cycle, as a utilization reference
(* always_ready *)
interface Csi2CoreTop_ifc#(numeric type n);
    (* always_enabled *)
    method Action                  raw(Vector#(n, Bit#(8)) bytes);
    (* always_enabled *)
    method Action                  settings(Csi2CoreSettings_t s);
    (* always_enabled *)
    method Action                  armed(Vector#(n, Bool) a);
    method Maybe#(Csi2Event_t#(n)) out;
endinterface

(* synthesize *)
module mkCsi2CoreTop(Csi2CoreTop_ifc#(MipiLanes));
    Csi2Core_ifc#(MipiLanes)        i_core <- mkCsi2Core(mipi_cfg.debug);
    RWire#(Csi2Event_t#(MipiLanes)) w_out  <- mkRWire;

    rule r_out;
        w_out.wset(i_core.out.first);
        i_core.out.deq;
    endrule

    method Action raw(b);
        i_core.raw(b);
    endmethod

    method Action settings(s);
        i_core.settings(s);
    endmethod

    method Action armed(a);
        i_core.armed(a);
    endmethod

    method out = w_out.wget;
endmodule

endpackage
