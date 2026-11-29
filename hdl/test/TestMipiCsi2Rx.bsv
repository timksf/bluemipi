package TestMipiCsi2Rx;

import Connectable :: *;
import GetPut :: *;
import RegFile :: *;
import StmtFSM :: *;
import Vector :: *;
import AXI4_Stream :: *;

import BlueCSRCore :: *;

import TestHelper :: *;
import BlueMipi :: *;

/*
 * mipi_csi2_rx with a front end replaying test/data/csi2_rx.hex (csi2_stim.py) in the system clock, HS only.
 * Pass 1 forwards everything, pass 2 filters VC 0 / DT 0x2B and expects 3 lines per frame. Without stats
 * (TestMipiCsi2RxMin) the statistics registers read zero.
 */
(* synthesize *)
module [Module] mkTestMipiCsi2Rx(TestHelper::TestHandler);
    TestHelper::TestHandler i_test <- mkTestMipiCsi2RxWith(True);
    return i_test;
endmodule

module [Module] mkTestMipiCsi2RxWith#(Bool stats)(TestHelper::TestHandler);
    Clock clk <- exposeCurrentClock;
    Reset rst <- exposeCurrentReset;

    RegFile#(UInt#(12), Bit#(16)) i_stim   <- mkRegFileLoad("../../test/data/csi2_rx.hex", 0, 4095);
    Reg#(UInt#(13))               rg_pos   <- mkReg(4096);
    Reg#(UInt#(32))               rg_lines <- mkReg(0);
    Reg#(UInt#(32))               rg_errs  <- mkReg(0);
    Reg#(Bit#(32))                rg_rd    <- mkReg(0);

    DphyFrontEnd_ifc#(2) fe = interface DphyFrontEnd_ifc;
        interface clk_byte = clk;
        interface rst_byte = rst;
        method Vector#(2, Bit#(8)) bytes;
            Bit#(16) w = rg_pos < 4096 ? i_stim.sub(truncate(rg_pos)) : 'hffff;
            return unpack(w);
        endmethod
        method Action load_taps(taps);
        endmethod
    endinterface;

    MipiCsi2RxCfg_t cfg = MipiCsi2RxCfg_t {
        lp_filter:  2,
        ms_cycles:  1000,
        axis_depth: 64,
        taps:       0,
        stats:      stats,
        debug:      stats
    };

    BlueCSRAccess_ifc#(32, 32, 0, MipiCsi2RxBlock_ifc#(2)) i_regs <- create_blue_csr(mipi_csi2_rx(cfg, fe), False);
    MipiCsi2RxBlock_ifc#(2)                                dut     = i_regs.internal;
    AXI4_Stream_Rd#(16, 1)                                 i_axis <- mkAXI4_Stream_Rd(2);

    mkConnection(dut.data.axis, i_axis.fab);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_feed;
        dut.data.lp('b11, replicate('b11));
        if(rg_pos < 4096) rg_pos <= rg_pos + 1;
    endrule

    rule r_axis;
        let b <- i_axis.pkg.get;
        if(b.last) rg_lines <= rg_lines + 1;
    endrule

    function Action csr_put(Bool wr, Bit#(32) addr, Bit#(32) data) = i_regs.external.request.put(BlueCSR_Req_t {
        wr:    wr,
        addr:  addr,
        wdata: data,
        wstrb: 'hf,
        prot:  CSR_SECURE
    });

    function Stmt wr(Bit#(32) addr, Bit#(32) data) = seq
        csr_put(True, addr, data);
        action let r <- i_regs.external.response.get; endaction
    endseq;

    function Stmt expect_rd(String name, Bit#(32) addr, Bit#(32) want) = seq
        csr_put(False, addr, 0);
        action
            let r <- i_regs.external.response.get;
            if(r.rdata != want) begin
                $display("ERROR: %s = %08x, expected %08x", name, r.rdata, want);
                rg_errs <= rg_errs + 1;
            end else begin
                $display("ok    %s = %08x", name, r.rdata);
            end
        endaction
    endseq;

    //statistics registers read zero without stats
    //names avoid the word error, BSVTools fails a test that logs it
    function Stmt expect_stat(String name, Bit#(32) addr, Bit#(32) want) = expect_rd(name, addr, stats ? want : 0);

    function Stmt pass = seq
        rg_pos <= 0;
        await(rg_pos == 4096);
        repeat(64) noAction;
    endseq;

    Stmt s = seq
        expect_rd("ID",           'h00, 'h43534932);
        wr('h04, 'h29);                             //enable, AXI stream, 2 lanes, no LP gating
        pass;
        expect_stat("FRAMES",       'h50, 3);
        expect_stat("FRAME_ENDS",   'h54, 4);
        expect_stat("LONG",         'h58, 7);
        expect_stat("SHORT",        'h5c, 8);
        expect_stat("CRC_OK",       'h68, 7);
        expect_stat("CRC_BAD",      'h6c, 0);
        expect_stat("ECC_BAD_HDRS", 'h64, 0);
        expect_stat("LAST_SHORT",   'h40, 'h1234_0008);
        expect_stat("FRAME",        'h30, 'h0000_0002);
        expect_stat("AXIS_FRAMES",  'h88, 3);
        expect_stat("AXIS_LINES",   'h8c, 7);
        action
            if(rg_lines != 7) begin
                $display("ERROR: %0d stream lines, expected 7", rg_lines);
                rg_errs <= rg_errs + 1;
            end
        endaction
        //pass 2: VC 0 and DT 0x2B only, 3 lines per frame, frame error interrupt
        wr('h48, 'hf);
        wr('h28, 'hff);
        wr('h20, 'h3f2b01);
        wr('h24, 3);
        wr('h2c, 'h10);
        wr('h78, 0);
        pass;
        expect_stat("AXIS_FRAMES",  'h88, 5);
        expect_stat("AXIS_LINES",   'h8c, 12);
        expect_rd("FRAME_FLAGS",  'h48, 'b1110);
        expect_stat("FRAME_FAILS",  'h78, 3);
        expect_stat("FRAME_LINES",  'h34, 2);
        action
            if(!dut.irq) begin
                $display("ERROR: no interrupt");
                rg_errs <= rg_errs + 1;
            end
        endaction
        wr('h28, 'h10);
        action
            if(dut.irq) begin
                $display("ERROR: interrupt not cleared");
                rg_errs <= rg_errs + 1;
            end
        endaction
        action
            if(rg_lines != 12) begin
                $display("ERROR: %0d stream lines, expected 12", rg_lines);
                rg_errs <= rg_errs + 1;
            end
        endaction
        if(rg_errs == 0) $display("PASS");
        else             $display("FAIL: %0d errors", rg_errs);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
