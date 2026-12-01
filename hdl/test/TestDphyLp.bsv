package TestDphyLp;

import StmtFSM :: *;
import Vector :: *;

import TestHelper :: *;
import DphyLp :: *;

//LP sequences on two data lanes and the clock lane, checks arming, the pulses and the glitch filter
(* synthesize *)
module [Module] mkTestDphyLp(TestHelper::TestHandler);
    DphyLp_ifc#(2)             dut    <- mkDphyLp(2);
    Reg#(Bit#(2))              rg_clk <- mkReg('b11);
    Reg#(Vector#(2, Bit#(2)))  rg_d   <- mkReg(replicate('b00));
    Reg#(Vector#(2, UInt#(8))) rg_sot <- mkReg(replicate(0));
    Reg#(Vector#(2, UInt#(8))) rg_eot <- mkReg(replicate(0));
    Reg#(Vector#(2, UInt#(8))) rg_esc <- mkReg(replicate(0));
    Reg#(UInt#(32))            rg_err <- mkReg(0);
    Reg#(UInt#(8))             rg_i   <- mkReg(0);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_drive;
        dut.lp(rg_clk, rg_d);
        dut.settle(20);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_count;
        Vector#(2, UInt#(8)) s = rg_sot;
        Vector#(2, UInt#(8)) e = rg_eot;
        Vector#(2, UInt#(8)) x = rg_esc;
        for(Integer l = 0; l < 2; l = l + 1) begin
            if(dut.sot[l]) s[l] = s[l] + 1;
            if(dut.eot[l]) e[l] = e[l] + 1;
            if(dut.esc[l]) x[l] = x[l] + 1;
        end
        rg_sot <= s;
        rg_eot <= e;
        rg_esc <= x;
    endrule

    function Action check(Bool c, String what) = action
        if(!c) begin
            $display("ERROR: %s", what);
            rg_err <= rg_err + 1;
        end
    endaction;

    function Stmt hold(Bit#(2) v, Integer cycles) = seq
        rg_d <= replicate(v);
        for(rg_i <= 0; rg_i < fromInteger(cycles); rg_i <= rg_i + 1) noAction;
    endseq;

    Stmt s = seq
        //reset ends inside a burst, the lane waits for the first LP-11
        hold('b00, 40);
        check(!dut.armed[0] && dut.state[0] == LP_WAIT_STOP, "not armed before the first stop");
        hold('b11, 10);
        check(dut.state[0] == LP_STOP, "stop after LP-11");
        //regular start: LP-01, LP-00, burst, back to LP-11
        hold('b10, 8);
        check(!dut.armed[0] && dut.state[0] == LP_HS_REQUEST, "not armed during the HS request");
        hold('b00, 8);
        check(!dut.armed[0] && dut.state[0] == LP_HS, "not armed before the settle time");
        hold('b00, 22);
        check(dut.armed[1] && dut.state[1] == LP_HS, "HS after LP-00");
        hold('b11, 10);
        check(!dut.armed[0] && dut.state[0] == LP_STOP, "stop after the burst");
        //LP-01 too weak to see: straight to LP-00
        hold('b00, 20);
        check(dut.armed[0], "armed on LP-00 from stop");
        hold('b11, 10);
        //escape entry does not arm
        hold('b01, 10);
        check(!dut.armed[0] && dut.state[0] == LP_ESCAPE, "escape on LP-10");
        hold('b11, 10);
        //a one-cycle glitch to LP-00 is filtered
        rg_d <= replicate('b00);
        rg_d <= replicate('b11);
        repeat(10) noAction;
        check(!dut.armed[0] && dut.state[0] == LP_STOP, "glitch filtered");
        //clock lane: continuous HS reads LP-00, LP-11 is stop
        rg_clk <= 'b00;
        repeat(8) noAction;
        check(dut.clk_hs, "clock lane in HS");
        rg_clk <= 'b11;
        repeat(8) noAction;
        check(!dut.clk_hs, "clock lane stopped");
        check(rg_sot[0] == 2 && rg_sot[1] == 2, "two starts per lane");
        check(rg_eot[0] == 2 && rg_eot[1] == 2, "two ends per lane");
        check(rg_esc[0] == 1 && rg_esc[1] == 1, "one escape per lane");
        if(rg_err == 0) $display("PASS: DphyLp");
        else            $display("ERROR: %0d failures", rg_err);
    endseq;
    FSM i_fsm <- mkFSM(s);

    method Action go = i_fsm.start;
    method Bool done = i_fsm.done;
endmodule

endpackage
