package Csi2Test;

import FIFOF :: *;
import RegFile :: *;
import StmtFSM :: *;
import Vector :: *;

import TestHelper :: *;
import Csi2Core :: *;

typedef 16384 Csi2StimWords;

/*
 * Replays test/data/csi2_L<n>_free.hex (lp_gate off) and then csi2_L<n>_lp.hex (lp_gate on) into mkCsi2Core and
 * prints every event, csi2_stim.py --check compares the log. The stimulus path is relative to BUILDDIR=build/<name>.
 * lanes only carries the lane count n. mkCsi2TestWith runs m of n built lanes through a lane map and inversion.
 */
module mkCsi2Test#(Vector#(n, Bit#(0)) lanes)(TestHelper::TestHandler)
    provisos(
        Mul#(n, 8, dw),
        Add#(dw, a__, 32)
    );
    String               stem     = "../../test/data/csi2_L" + integerToString(valueOf(n)) + "_";
    Vector#(4, UInt#(2)) identity = map(fromInteger, genVector);
    let                  i_test  <- mkCsi2TestWith(lanes, valueOf(n), identity, 0, stem);
    return i_test;
endmodule

module mkCsi2TestWith#(Vector#(n, Bit#(0)) lanes, Integer m, Vector#(4, UInt#(2)) lane_map, Bit#(4) invert, String stem)(TestHelper::TestHandler)
    provisos(
        Mul#(n, 8, dw),
        Add#(dw, a__, 32)
    );
    Csi2Core_ifc#(n)               dut      <- mkCsi2Core(False);
    RegFile#(UInt#(14), Bit#(40))  i_free   <- mkRegFileLoad(stem + "free.hex", 0, fromInteger(valueOf(Csi2StimWords) - 1));
    RegFile#(UInt#(14), Bit#(40))  i_lp     <- mkRegFileLoad(stem + "lp.hex", 0, fromInteger(valueOf(Csi2StimWords) - 1));
    Reg#(UInt#(15))                rg_cycle <- mkReg(0);
    Reg#(Bool)                     rg_run   <- mkReg(False);
    Reg#(Bool)                     rg_lp    <- mkReg(False);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_feed;
        Bool     live = rg_run && rg_cycle < fromInteger(valueOf(Csi2StimWords));
        Bit#(40) w    = 'hff_ffff_ffff;
        if(live) w = rg_lp ? i_lp.sub(truncate(rg_cycle)) : i_free.sub(truncate(rg_cycle));
        Vector#(n, Bit#(8)) bytes = newVector;
        Vector#(n, Bool)    armed = newVector;
        for(Integer l = 0; l < valueOf(n); l = l + 1) begin
            bytes[l] = w[8 * l + 7:8 * l];
            armed[l] = w[32 + l] == 1;
        end
        dut.raw(bytes);
        dut.armed(armed);
        dut.settings(Csi2CoreSettings_t {
            enable:      rg_run,
            bit_reverse: False,
            lp_gate:     rg_lp,
            lanes:       fromInteger(m),
            lane_map:    lane_map,
            invert:      invert
        });
        if(rg_run) rg_cycle <= rg_cycle + 1;
    endrule

    rule r_print;
        let o = dut.out.first;
        dut.out.deq;
        case(o) matches
            tagged Header .h:   $display("H %0d %02x %04x %0d", h.vc, h.dt, h.wc, h.corrected ? 1 : 0);
            tagged Payload .p: begin
                //bytes beyond count belong to the CRC or the trail, they are masked
                Vector#(n, Bit#(8)) d = p.data;
                for(Integer i = 0; i < valueOf(n); i = i + 1)
                    if(fromInteger(i) >= p.count) d[i] = 0;
                Bit#(32) v = zeroExtend(pack(d));
                if(m == 1)      $display("P %02x %0d %0d", v[7:0], p.count, p.last ? 1 : 0);
                else if(m == 2) $display("P %04x %0d %0d", v[15:0], p.count, p.last ? 1 : 0);
                else            $display("P %08x %0d %0d", v, p.count, p.last ? 1 : 0);
            end
            tagged LongEnd .ok: $display("L %0d", ok ? 1 : 0);
            tagged EccError .x: $display("E %06x", x);
            tagged LaneTimeout: $display("T");
            tagged EotAbort:    $display("A");
            default:            noAction;
        endcase
    endrule

    rule r_overflow (dut.overflow);
        $display("ERROR: output overflow");
    endrule

    Stmt s = seq
        $display("PHASE free");
        rg_run <= True;
        await(rg_cycle == fromInteger(valueOf(Csi2StimWords)));
        rg_run <= False;
        repeat(8) noAction;
        rg_cycle <= 0;
        rg_lp    <= True;
        $display("PHASE lp");
        rg_run <= True;
        await(rg_cycle == fromInteger(valueOf(Csi2StimWords)));
        repeat(8) noAction;
        $display("DONE");
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
