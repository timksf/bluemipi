package TestCsi2Axis;

import BuildVector :: *;
import FIFOF :: *;
import GetPut :: *;
import Connectable :: *;
import StmtFSM :: *;
import Vector :: *;
import AXI4_Stream :: *;

import TestHelper :: *;
import Csi2Core :: *;
import Csi2Axis :: *;

//frame start and two 5-byte lines (DT 0x2B) on two lanes, checks all six beats
(* synthesize *)
module [Module] mkTestCsi2Axis(TestHelper::TestHandler);
    FIFOF#(Csi2Event_t#(2)) f_in    <- mkSizedFIFOF(16);
    Csi2Axis_ifc#(2)        dut     <- mkCsi2Axis(f_in);
    AXI4_Stream_Rd#(16, 1)  i_rx    <- mkAXI4_Stream_Rd(2);
    Reg#(UInt#(8))          rg_beat <- mkReg(0);
    Reg#(UInt#(32))         rg_err  <- mkReg(0);

    mkConnection(dut.axis, i_rx.fab);

    function Csi2Event_t#(2) pl(Bit#(8) a, Bit#(8) b, Integer cnt, Bool last) =
        tagged Payload Csi2Payload_t {
            data:  vec(a, b),
            count: fromInteger(cnt),
            last:  last
        };

    //expected beats: {data, keep, last, user}
    function Tuple4#(Bit#(16), Bit#(2), Bool, Bit#(1)) beat(UInt#(8) i);
        case(i)
            0: return tuple4('h0201, 'b11, False, 1);
            1: return tuple4('h0403, 'b11, False, 0);
            2: return tuple4('h0005, 'b01, True,  0);
            3: return tuple4('h1211, 'b11, False, 0);
            4: return tuple4('h1413, 'b11, False, 0);
            default: return tuple4('h0015, 'b01, True, 0);
        endcase
    endfunction

    rule r_rx;
        let p <- i_rx.pkg.get;
        match { .d, .k, .l, .u } = beat(rg_beat);
        Bit#(16) masked = k == 'b01 ? zeroExtend(p.data[7:0]) : p.data;
        Bool data_ok = masked == d && p.keep == k;
        Bool side_ok = p.last == l && p.user == u && p.id == 'h2b;
        if(!data_ok || !side_ok) begin
            $display("ERROR: beat %0d data %04x keep %b last %0d user %0d id %02x", rg_beat, p.data, p.keep, p.last, p.user, p.id);
            rg_err <= rg_err + 1;
        end
        rg_beat <= rg_beat + 1;
    endrule

    Stmt s = seq
        f_in.enq(tagged Header Csi2Header_t { vc: 0, dt: 'h00, wc: 1, corrected: False });
        f_in.enq(tagged Header Csi2Header_t { vc: 0, dt: 'h2b, wc: 5, corrected: False });
        f_in.enq(pl('h01, 'h02, 2, False));
        f_in.enq(pl('h03, 'h04, 2, False));
        f_in.enq(pl('h05, 'hcc, 1, True));
        f_in.enq(tagged LongEnd True);
        f_in.enq(tagged Header Csi2Header_t { vc: 0, dt: 'h2b, wc: 5, corrected: False });
        f_in.enq(pl('h11, 'h12, 2, False));
        f_in.enq(pl('h13, 'h14, 2, False));
        f_in.enq(pl('h15, 'hdd, 1, True));
        f_in.enq(tagged LongEnd False);
        f_in.enq(tagged Header Csi2Header_t { vc: 0, dt: 'h01, wc: 1, corrected: False });
        await(rg_beat == 6);
        if(rg_err == 0) $display("PASS: 6 beats");
        else            $display("ERROR: %0d mismatches", rg_err);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
